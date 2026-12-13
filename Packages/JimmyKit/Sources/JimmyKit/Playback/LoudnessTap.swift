import Foundation
import AVFoundation

#if canImport(MediaToolbox)
import AudioToolbox
import MediaToolbox
import Synchronization

/// Carries the volume boost settings to the audio thread and owns the DSP that runs there.
///
/// The main thread changes the settings through atomics; the audio thread reads them in
/// `process`. The processor and follower are created in `prepare`, which the system always calls
/// before the first `process`, so no allocation happens on the audio thread.
nonisolated final class LoudnessTapState: @unchecked Sendable {
    private enum Layout {
        case planar(channels: Int)
        case interleaved(channels: Int)
    }

    private let boostCode: Atomic<UInt8>
    private let voiceClarity: Atomic<Bool>
    private let hasKnownLUFS: Atomic<Bool>
    private let knownLUFSBits: Atomic<UInt64>
    private let hasEstimatedLUFS: Atomic<Bool>
    private let estimatedLUFSBits: Atomic<UInt64>
    private let metering: Atomic<Bool>
    private let levelBits: Atomic<UInt32>
    private var voiceEQ: VoiceEQ?
    private var processor: LoudnessProcessor?
    private var follower: LoudnessFollower?
    private var layout: Layout?
    /// Whether the last buffer skipped processing (metering only). Audio thread only.
    private var bypassed = false

    init(boost: VolumeBoost, voiceClarity: Bool, measuredLUFS: Double? = nil, metering: Bool = false) {
        boostCode = Atomic(Self.encode(boost))
        self.voiceClarity = Atomic(voiceClarity)
        self.metering = Atomic(metering)
        levelBits = Atomic(0)
        if let measuredLUFS, measuredLUFS.isFinite {
            knownLUFSBits = Atomic(measuredLUFS.bitPattern)
            hasKnownLUFS = Atomic(true)
        } else {
            knownLUFSBits = Atomic(0)
            hasKnownLUFS = Atomic(false)
        }
        hasEstimatedLUFS = Atomic(false)
        estimatedLUFSBits = Atomic(0)
    }

    var estimatedLUFS: Double? {
        guard hasEstimatedLUFS.load(ordering: .acquiring) else { return nil }
        let value = Double(bitPattern: estimatedLUFSBits.load(ordering: .relaxed))
        return value.isFinite ? value : nil
    }

    /// RMS of the last buffer played, 0...1 linear. Only measured while metering is on; 0 otherwise,
    /// even if a buffer that started before metering went off publishes a reading afterwards.
    var outputLevel: Float {
        guard metering.load(ordering: .relaxed) else { return 0 }
        return Float(bitPattern: levelBits.load(ordering: .relaxed))
    }

    func setMetering(_ enabled: Bool) {
        // Clear first, so turning metering back on never shows the previous session's reading.
        levelBits.store(0, ordering: .relaxed)
        metering.store(enabled, ordering: .relaxed)
    }

    var currentTargetGainDB: Double? {
        processor?.targetGainDB
    }

    func update(boost: VolumeBoost, voiceClarity: Bool, measuredLUFS: Double?) {
        boostCode.store(Self.encode(boost), ordering: .relaxed)
        self.voiceClarity.store(voiceClarity, ordering: .relaxed)
        if let measuredLUFS, measuredLUFS.isFinite {
            knownLUFSBits.store(measuredLUFS.bitPattern, ordering: .relaxed)
            hasKnownLUFS.store(true, ordering: .releasing)
        } else {
            hasKnownLUFS.store(false, ordering: .releasing)
        }
    }

    func prepare(sampleRate: Double, format: AudioStreamBasicDescription) {
        let channels = Int(format.mChannelsPerFrame)
        let isFloat32 = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        guard isFloat32, (1...2).contains(channels), sampleRate > 0 else {
            layout = nil
            return
        }
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        layout = planar ? .planar(channels: channels) : .interleaved(channels: channels)
        let boost = Self.decode(boostCode.load(ordering: .relaxed))
        let initialLUFS: Double? = if hasKnownLUFS.load(ordering: .acquiring) {
            Double(bitPattern: knownLUFSBits.load(ordering: .relaxed))
        } else {
            nil
        }
        voiceEQ = VoiceEQ(sampleRate: sampleRate)
        processor = LoudnessProcessor(
            sampleRate: sampleRate,
            gainDB: boost.gainDB(measuredLUFS: initialLUFS),
            compressorEnabled: boost.usesCompressor,
            gainTimeConstant: 1.0
        )
        follower = LoudnessFollower(sampleRate: sampleRate, channelCount: channels)
    }

    func unprepare() {
        layout = nil
        processor = nil
        follower = nil
        voiceEQ = nil
    }

    func process(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard let processor, let follower, let voiceEQ, let layout, frameCount > 0 else { return }
        let boost = Self.decode(boostCode.load(ordering: .relaxed))
        processor.compressorEnabled = boost.usesCompressor
        let meters = metering.load(ordering: .relaxed)

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        let left: UnsafeMutablePointer<Float>
        var right: UnsafeMutablePointer<Float>?
        let stride: Int
        switch layout {
        case .planar(let channels):
            guard buffers.count >= channels, let first = buffers[0].mData else { return }
            left = first.assumingMemoryBound(to: Float.self)
            if channels == 2 {
                guard let second = buffers[1].mData else { return }
                right = second.assumingMemoryBound(to: Float.self)
            }
            stride = 1
        case .interleaved(let channels):
            guard buffers.count >= 1, let first = buffers[0].mData else { return }
            left = first.assumingMemoryBound(to: Float.self)
            if channels == 2 { right = left + 1 }
            stride = channels
        }

        // Metering alone (the Now Playing glow) leaves the audio untouched.
        guard boost != .off || voiceClarity.load(ordering: .relaxed) else {
            bypassed = true
            if meters { measureLevel(left: left, right: right, frameCount: frameCount, stride: stride) }
            return
        }
        if bypassed {
            // Processing resumes: don't replay audio the limiter held from before the bypass.
            bypassed = false
            processor.reset()
            voiceEQ.reset()
        }

        follower.process(
            left: UnsafePointer(left),
            right: right.map { UnsafePointer($0) },
            frameCount: frameCount,
            leftStride: stride,
            rightStride: stride
        )
        if let estimate = follower.estimatedLUFS, estimate.isFinite {
            estimatedLUFSBits.store(estimate.bitPattern, ordering: .relaxed)
            hasEstimatedLUFS.store(true, ordering: .releasing)
        }
        let effectiveLUFS: Double? = if hasKnownLUFS.load(ordering: .acquiring) {
            Double(bitPattern: knownLUFSBits.load(ordering: .relaxed))
        } else {
            follower.estimatedLUFS
        }
        processor.targetGainDB = boost.gainDB(measuredLUFS: effectiveLUFS)
        if voiceClarity.load(ordering: .relaxed) {
            voiceEQ.process(left: left, right: right, frameCount: frameCount, leftStride: stride, rightStride: stride)
        }
        processor.process(left: left, right: right, frameCount: frameCount, leftStride: stride, rightStride: stride)
        if meters { measureLevel(left: left, right: right, frameCount: frameCount, stride: stride) }
    }

    /// Stores the buffer's RMS across its channels. No allocation, no locks: safe on the audio thread.
    private func measureLevel(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frameCount: Int, stride: Int) {
        var sum: Float = 0
        for frame in 0..<frameCount {
            let l = left[frame * stride]
            sum += l * l
            if let right {
                let r = right[frame * stride]
                sum += r * r
            }
        }
        let samples = Float(frameCount * (right == nil ? 1 : 2))
        let level = (sum / samples).squareRoot()
        levelBits.store(level.isFinite ? level.bitPattern : 0, ordering: .relaxed)
    }

    private static func encode(_ boost: VolumeBoost) -> UInt8 {
        switch boost {
        case .off: 0
        case .normal: 1
        case .high: 2
        }
    }

    private static func decode(_ code: UInt8) -> VolumeBoost {
        switch code {
        case 1: .normal
        case 2: .high
        default: .off
        }
    }
}

// MARK: - MTAudioProcessingTap plumbing

private nonisolated func tapInit(
    _ tap: MTAudioProcessingTap,
    _ clientInfo: UnsafeMutableRawPointer?,
    _ storageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
    storageOut.pointee = clientInfo
}

private nonisolated func tapFinalize(_ tap: MTAudioProcessingTap) {
    Unmanaged<LoudnessTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private nonisolated func tapPrepare(
    _ tap: MTAudioProcessingTap,
    _ maxFrames: CMItemCount,
    _ format: UnsafePointer<AudioStreamBasicDescription>
) {
    let state = Unmanaged<LoudnessTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    state.prepare(sampleRate: format.pointee.mSampleRate, format: format.pointee)
}

private nonisolated func tapUnprepare(_ tap: MTAudioProcessingTap) {
    Unmanaged<LoudnessTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().unprepare()
}

private nonisolated func tapProcess(
    _ tap: MTAudioProcessingTap,
    _ frames: CMItemCount,
    _ flags: MTAudioProcessingTapFlags,
    _ bufferList: UnsafeMutablePointer<AudioBufferList>,
    _ framesOut: UnsafeMutablePointer<CMItemCount>,
    _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    let status = MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut)
    guard status == noErr else { return }
    let state = Unmanaged<LoudnessTapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    state.process(bufferList, frameCount: framesOut.pointee)
}

enum LoudnessTap {
    /// An audio mix that runs `state`'s processing on `track`, or `nil` when the tap can't be made.
    /// The mix keeps `state` alive for as long as the tap exists.
    static func audioMix(for track: AVAssetTrack, state: LoudnessTapState) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(state).toOpaque(),
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: tapUnprepare,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard status == noErr, let tap else {
            // The tap was not created, so finalize will never balance the retain above.
            Unmanaged.passUnretained(state).release()
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}
#endif
