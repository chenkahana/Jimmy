import Foundation
import Testing
@testable import JimmyKit

#if canImport(MediaToolbox)
import AudioToolbox

struct LoudnessTapStateTests {
    private let sampleRate = 48_000.0

    private func makeMonoFormat() -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    private func processMono(_ state: LoudnessTapState, samples: inout [Float]) {
        samples.withUnsafeMutableBufferPointer { buffer in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(buffer.count * MemoryLayout<Float>.size),
                    mData: buffer.baseAddress
                )
            )
            state.process(&list, frameCount: buffer.count)
        }
    }

    private func rms(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return sqrt(sum / Double(samples.count))
    }

    @Test func knownMeasuredLUFSTakesPrecedenceImmediatelyWithoutWarmUp() throws {
        let state = LoudnessTapState(boost: .normal, voiceClarity: false, measuredLUFS: -22)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        // Short buffer (0.2 s) is well below LoudnessFollower's 0.8 s warm-up.
        var samples = LoudnessTestSignals.sine(amplitude: 0.1, seconds: 0.2)
        let inputRMS = rms(samples)
        processMono(state, samples: &samples)

        #expect(state.estimatedLUFS == nil)
        #expect(state.currentTargetGainDB == 6)

        // Gain (+6 dB ≈ 2x) must already be active from the start of the buffer.
        let tailRMS = rms(Array(samples.dropFirst(2_000)))
        let appliedGainDB = 20 * log10(tailRMS / inputRMS)
        #expect(abs(appliedGainDB - 6) < 0.25)
    }

    @Test func fallsBackToFollowerWhenMeasuredLUFSIsNilAndExposesLearnedEstimate() throws {
        let state = LoudnessTapState(boost: .normal, voiceClarity: false, measuredLUFS: nil)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        var warmUp = LoudnessTestSignals.sine(amplitude: 0.05, seconds: 0.5)
        processMono(state, samples: &warmUp)
        #expect(state.estimatedLUFS == nil)
        #expect(state.currentTargetGainDB == 0)

        var body = LoudnessTestSignals.sine(amplitude: 0.05, seconds: 1.5)
        processMono(state, samples: &body)
        let learned = try #require(state.estimatedLUFS)
        #expect(abs(learned - -29.01) < 1.0)
        let expectedGain = VolumeBoost.normal.gainDB(measuredLUFS: learned)
        let targetGain = try #require(state.currentTargetGainDB)
        #expect(abs(targetGain - expectedGain) < 0.001)
    }

    @Test func midPlaybackUpdateSwitchesBetweenFollowerAndKnownLUFS() throws {
        let state = LoudnessTapState(boost: .normal, voiceClarity: false, measuredLUFS: nil)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        var initial = LoudnessTestSignals.sine(amplitude: 0.05, seconds: 1.2)
        processMono(state, samples: &initial)
        let learned = try #require(state.estimatedLUFS)
        let followerGain = VolumeBoost.normal.gainDB(measuredLUFS: learned)
        #expect(abs((state.currentTargetGainDB ?? 0) - followerGain) < 0.001)

        state.update(boost: .normal, voiceClarity: false, measuredLUFS: -20)
        var chunk = LoudnessTestSignals.sine(amplitude: 0.05, seconds: 0.1)
        processMono(state, samples: &chunk)
        #expect(state.currentTargetGainDB == 4)

        state.update(boost: .normal, voiceClarity: false, measuredLUFS: nil)
        var fallback = LoudnessTestSignals.sine(amplitude: 0.05, seconds: 0.1)
        processMono(state, samples: &fallback)
        let updatedLearned = try #require(state.estimatedLUFS)
        #expect(abs((state.currentTargetGainDB ?? 0) - VolumeBoost.normal.gainDB(measuredLUFS: updatedLearned)) < 0.001)
    }

    @Test func clampsExtremeKnownLUFSAndZeroesGainWhenOff() {
        let state = LoudnessTapState(boost: .normal, voiceClarity: false, measuredLUFS: -50)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        var samples = LoudnessTestSignals.sine(amplitude: 0.05, seconds: 0.1)
        processMono(state, samples: &samples)
        #expect(state.currentTargetGainDB == VolumeBoost.maxGainDB)

        state.update(boost: .normal, voiceClarity: false, measuredLUFS: 0)
        processMono(state, samples: &samples)
        #expect(state.currentTargetGainDB == -VolumeBoost.maxGainDB)

        state.update(boost: .off, voiceClarity: true, measuredLUFS: -25)
        processMono(state, samples: &samples)
        #expect(state.currentTargetGainDB == 0)

        state.update(boost: .normal, voiceClarity: false, measuredLUFS: .nan)
        processMono(state, samples: &samples)
        #expect(state.currentTargetGainDB == 0)
    }

    @Test func meteringAloneMeasuresLevelAndLeavesAudioUntouched() {
        let state = LoudnessTapState(boost: .off, voiceClarity: false, metering: true)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        let input = LoudnessTestSignals.sine(amplitude: 0.2, seconds: 0.1)
        var samples = input
        processMono(state, samples: &samples)

        #expect(samples == input)
        #expect(abs(Double(state.outputLevel) - 0.2 / 2.0.squareRoot()) < 0.001)
    }

    @Test func levelStaysZeroUntilMeteringIsOnAndResetsWhenOff() {
        let state = LoudnessTapState(boost: .normal, voiceClarity: false, measuredLUFS: -16)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        var samples = LoudnessTestSignals.sine(amplitude: 0.2, seconds: 0.1)
        processMono(state, samples: &samples)
        #expect(state.outputLevel == 0)

        state.setMetering(true)
        processMono(state, samples: &samples)
        #expect(state.outputLevel > 0)

        state.setMetering(false)
        #expect(state.outputLevel == 0)
    }

    @Test func levelReadsZeroWhileMeteringIsOffEvenIfABufferPublishesLate() {
        let state = LoudnessTapState(boost: .off, voiceClarity: false, metering: true)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())
        var samples = LoudnessTestSignals.sine(amplitude: 0.2, seconds: 0.1)

        state.setMetering(false)
        // Stands in for a callback that read the flag as on just before it went off.
        state.setMetering(true)
        processMono(state, samples: &samples)
        state.setMetering(false)
        #expect(state.outputLevel == 0)

        state.setMetering(true)
        #expect(state.outputLevel == 0)
    }

    @Test func resumingAfterAMeteringOnlyStretchDoesNotReplayHeldAudio() {
        let state = LoudnessTapState(boost: .normal, voiceClarity: false, measuredLUFS: -16, metering: true)
        state.prepare(sampleRate: sampleRate, format: makeMonoFormat())

        var loud = LoudnessTestSignals.sine(amplitude: 0.2, seconds: 0.1)
        processMono(state, samples: &loud)

        state.update(boost: .off, voiceClarity: false, measuredLUFS: -16)
        var bypassed = LoudnessTestSignals.sine(amplitude: 0.2, seconds: 0.1)
        processMono(state, samples: &bypassed)

        state.update(boost: .normal, voiceClarity: false, measuredLUFS: -16)
        var silence = [Float](repeating: 0, count: 4_800)
        processMono(state, samples: &silence)
        #expect(silence.allSatisfy { $0 == 0 })
    }
}
#endif
