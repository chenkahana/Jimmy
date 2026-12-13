import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct PerEpisodeLoudnessTests {
    private func makeEpisode(title: String = "Episode") -> Episode {
        Episode(title: title, audioURL: URL(string: "https://example.com/\(UUID().uuidString).mp3"), duration: 1_000)
    }

    @Test func loadsStoredMeasuredLUFSBeforeEngineLoadAndClearsForUnanalyzedEpisode() async {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource(), clock: FakeClock())
        let analyzed = makeEpisode(title: "Analyzed")
        let unanalyzed = makeEpisode(title: "Unanalyzed")
        playback.audioAnalysisProvider = { id in
            guard id == analyzed.id else { return nil }
            return AudioAnalysis(episodeID: id, integratedLUFS: -19.5, samplePeak: 0.9, silenceRanges: [SilenceRange(start: 10, end: 11)])
        }

        await playback.load(episode: analyzed, startPlaying: true)
        #expect(engine.measuredLUFS == -19.5)
        #expect(engine.loadedMeasuredLUFS.last == -19.5)
        #expect(playback.silenceRanges == [SilenceRange(start: 10, end: 11)])

        await playback.load(episode: unanalyzed, startPlaying: true)
        #expect(engine.measuredLUFS == nil)
        #expect(engine.loadedMeasuredLUFS == [-19.5, nil])
        #expect(playback.silenceRanges.isEmpty)
    }

    @Test func liveMidPlayHandoffUpdatesMeasuredLUFSAndSilenceRanges() async {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource(), clock: FakeClock())
        let episode = makeEpisode()
        playback.setSkipSilence(true)
        await playback.load(episode: episode, startPlaying: true)
        #expect(engine.measuredLUFS == nil)

        let other = AudioAnalysis(episodeID: UUID(), integratedLUFS: -12, samplePeak: 0.8, silenceRanges: [SilenceRange(start: 1, end: 2)])
        playback.applyAudioAnalysis(other)
        #expect(engine.measuredLUFS == nil)
        #expect(playback.silenceRanges.isEmpty)

        let analysis = AudioAnalysis(episodeID: episode.id, integratedLUFS: -21.2, samplePeak: 0.75, silenceRanges: [SilenceRange(start: 5, end: 6)])
        playback.applyAudioAnalysis(analysis)
        #expect(engine.measuredLUFS == -21.2)
        #expect(playback.silenceRanges == analysis.silenceRanges)
        #expect(engine.configuredSilenceRanges == analysis.silenceRanges)
    }

    @Test func persistsLearnedStreamLoudnessOnPauseSwitchAndFinish() async {
        let engine = FakePlayerEngine()
        let queueSource = FakeQueueSource()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: queueSource, clock: FakeClock())
        var saved: [(UUID, Double)] = []
        playback.saveLearnedLoudness = { id, lufs in saved.append((id, lufs)) }

        let first = makeEpisode(title: "First")
        let second = makeEpisode(title: "Second")
        await playback.load(episode: first, startPlaying: true)
        engine.learnedLUFS = -20.4

        await playback.pause()
        #expect(saved.count == 1)
        #expect(saved[0].0 == first.id)
        #expect(saved[0].1 == -20.4)

        // Switching episodes persists any refined learned value for the outgoing episode.
        engine.learnedLUFS = -20.9
        await playback.load(episode: second, startPlaying: true)
        #expect(saved.count == 2)
        #expect(saved[1].0 == first.id)
        #expect(saved[1].1 == -20.9)

        // Finishing an episode persists its learned value too.
        engine.learnedLUFS = -18.3
        await engine.simulateEndOfItem()
        #expect(saved.count == 3)
        #expect(saved[2].0 == second.id)
        #expect(saved[2].1 == -18.3)
    }

    @Test func doesNotOverwriteCompleteOfflineAnalysisWithStreamEstimate() async throws {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource(), clock: FakeClock())
        let episode = makeEpisode()
        let offline = AudioAnalysis(
            episodeID: episode.id,
            integratedLUFS: -17.5,
            samplePeak: 0.85,
            silenceRanges: [SilenceRange(start: 2, end: 3)]
        )
        playback.audioAnalysisProvider = { id in id == episode.id ? offline : nil }

        var saveCalls = 0
        playback.saveLearnedLoudness = { _, _ in saveCalls += 1 }

        await playback.load(episode: episode, startPlaying: true)
        engine.learnedLUFS = -23.0
        await playback.pause()
        await engine.simulateEndOfItem()
        #expect(saveCalls == 0)

        // Also verify mid-play handoff blocks later learned-loudness persistence.
        let streamed = makeEpisode(title: "Streamed")
        await playback.load(episode: streamed, startPlaying: true)
        engine.learnedLUFS = -24.0
        let arrived = AudioAnalysis(episodeID: streamed.id, integratedLUFS: -19.0, samplePeak: 0.7, silenceRanges: [])
        playback.applyAudioAnalysis(arrived)
        await playback.pause()
        #expect(saveCalls == 0)
    }

    @Test func allAudioEnhancementsDefaultToOff() {
        let engine = AVPlayerEngine()
        let playback = Playback(engine: FakePlayerEngine(), progressStore: FakeProgressStore(), queueSource: FakeQueueSource(), clock: FakeClock())
        #expect(VolumeBoost.defaultLevel == .off)
        #expect(engine.volumeBoost == .off)
        #expect(engine.voiceClarity == false)
        #expect(playback.skipSilenceEnabled == false)
    }
}
