import AVFoundation
import Foundation
import Testing
@testable import JimmyKit

/// What `Playback` does when iOS restarts its audio service. `AudioSessionController`, which gets the
/// notification, is iOS-only, so the app's tests cover that half.
@MainActor
struct MediaServicesResetTests {
    @Test func theEpisodeIsLoadedAgainOnceAtItsPositionPausedWithItsSettings() async {
        let (playback, engine, progress, _) = makeSUT()
        let episode = makeEpisode("A")
        let ranges = [SilenceRange(start: 60, end: 65)]
        playback.setRate(1.5)
        playback.setSkipSilence(true)
        await playback.load(episode: episode, startPlaying: true)
        playback.setSilenceRanges(ranges, for: episode.id)
        await engine.simulateTimeUpdate(42)

        await playback.recoverFromMediaServicesReset()
        #expect(engine.loadedURLs == [episode.audioURL, episode.audioURL])
        #expect(engine.loadedStartPositions.last == 42)
        #expect(engine.rate == 1.5)
        #expect(engine.configuredSilenceRanges == ranges)
        #expect(engine.skipSilenceConfiguredEnabled)
        #expect(!playback.isPlaying)
        #expect(playback.position == 42)
        #expect(playback.failure == nil)
        #expect(await progress.loadProgress(for: episode.id)?.position == 42)

        playback.play()
        #expect(playback.isPlaying)
        #expect(engine.loadedURLs.count == 2)
    }

    @Test func nothingLoadedMeansNothingToDo() async {
        let (playback, engine, progress, _) = makeSUT()
        await playback.recoverFromMediaServicesReset()
        await playback.load(episode: Episode(title: "No audio", audioURL: nil))
        await playback.recoverFromMediaServicesReset()
        await playback.load(episode: makeEpisode("A"))
        await playback.stop()
        let saves = progress.savedProgresses.count
        await playback.recoverFromMediaServicesReset()
        #expect(engine.loadedURLs.count == 1)
        #expect(progress.savedProgresses.count == saves)
    }

    @Test(arguments: [.endOfEpisode, .duration(600)] as [SleepTimerMode])
    func theSleepTimerNeitherFiresNorStops(mode: SleepTimerMode) async {
        let clock = FakeClock()
        let (playback, engine, _, queue) = makeSUT(clock: clock)
        let episode = makeEpisode("A")
        queue.queue = [episode, makeEpisode("B")]
        await playback.load(episode: episode, startPlaying: true)
        playback.startSleepTimer(mode)
        clock.advance(by: 585)
        await engine.simulateTimeUpdate(42)
        let volume = engine.volume

        await playback.recoverFromMediaServicesReset()
        #expect(playback.sleepTimerMode == mode)
        #expect(engine.volume == volume)
        #expect(playback.currentEpisode == episode)
        #expect(queue.removedIDs.isEmpty)

        playback.play()
        await engine.simulateTimeUpdate(43)
        #expect(playback.isPlaying)
        #expect(playback.sleepTimerMode == mode)
        clock.advance(by: 16)
        await engine.simulateTimeUpdate(44)
        #expect(playback.isPlaying == (mode == .endOfEpisode))
    }

    @Test func anItemTheResetFailedFirstStaysQuietAndRecovers() async {
        let (playback, engine, _, _) = makeSUT()
        await playback.load(episode: makeEpisode("A"), startPlaying: true)
        await engine.simulateTimeUpdate(30)
        await engine.simulateItemFailed(at: 0, reason: nil)
        #expect(playback.failure == nil)
        #expect(!playback.isPlaying)

        await playback.recoverFromMediaServicesReset()
        #expect(engine.loadedStartPositions.last == 30)
        playback.play()
        #expect(playback.isPlaying)
        #expect(engine.loadedURLs.count == 2)
    }

    @Test func aFinishedEpisodeStaysFinished() async {
        let (playback, engine, progress, _) = makeSUT()
        let episode = makeEpisode("A")
        await playback.load(episode: episode, startPlaying: true)
        await engine.simulateTimeUpdate(50)
        await engine.simulateEndOfItem()
        await playback.recoverFromMediaServicesReset()
        let saved = await progress.loadProgress(for: episode.id)
        #expect(saved?.isFinished == true)
        #expect(saved?.position == 0)
    }

    @Test func theHandoffEndsWithTheSuccessorItWaitedFor() async {
        let (playback, engine, _, queue) = makeSUT()
        let first = makeEpisode("A")
        queue.queue = [first, makeEpisode("B")]
        var held = 0
        playback.beginNaturalQueueHandoff = {
            held += 1
            return { held -= 1 }
        }
        await playback.load(episode: first, startPlaying: true)
        await engine.simulateEndOfItem()
        #expect(held == 1)
        await playback.recoverFromMediaServicesReset()
        #expect(held == 0)
        #expect(!playback.isPlaying)
    }

    @Test func aRealPlayerIsReplacedAndPlaysOnFromThePosition() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000 * 60))
        buffer.frameLength = buffer.frameCapacity
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)

        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .high
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        await playback.load(episode: Episode(title: "A", audioURL: url), startPlaying: true)
        await playback.seek(to: 20)
        try await waitFor("playback to pass the seek") { playback.position > 21 }

        let dead = try #require(engine.currentItem)
        await playback.recoverFromMediaServicesReset()
        let position = playback.position
        let replacement = try #require(engine.currentItem)
        #expect(replacement !== dead)
        #expect(!playback.isPlaying)
        try await waitFor("the audio processing to come back") { replacement.audioMix != nil }

        playback.play()
        try await waitFor("the new player to play on") { playback.position > position + 1 }
        #expect(playback.position < position + 10)
    }

    private func waitFor(_ what: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(predicate(), "Timed out waiting for \(what)")
    }

    private func makeSUT(
        clock: FakeClock = FakeClock()
    ) -> (Playback, FakePlayerEngine, FakeProgressStore, FakeQueueSource) {
        let engine = FakePlayerEngine()
        let progress = FakeProgressStore()
        let queue = FakeQueueSource()
        return (Playback(engine: engine, progressStore: progress, queueSource: queue, clock: clock), engine, progress, queue)
    }

    private func makeEpisode(_ title: String) -> Episode {
        Episode(title: title, audioURL: URL(string: "https://example.com/\(title).mp3"), duration: 100)
    }
}
