import AVFoundation
import Foundation
import Testing
@testable import JimmyKit

/// Drives real AVPlayer with synthetic local files. A file that is missing at first and written
/// later stands in for a stream whose first request failed.
@MainActor
struct FailedItemRecoveryTests {
    @Test func nextQueueItemThatFailsToLoadStopsReportingPlaybackAndPlayRetriesIt() async throws {
        let first = fixtureURL()
        let second = fixtureURL()
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        try writeSilence(seconds: 1, to: first)

        let ending = Episode(title: "Ending", audioURL: first)
        let next = Episode(title: "Next", audioURL: second)
        let queue = FakeQueueSource()
        queue.queue = [next]
        let progress = FakeProgressStore()
        await progress.saveProgress(Progress(episodeID: next.id, position: 5, duration: 20))
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .off
        let playback = Playback(engine: engine, progressStore: progress, queueSource: queue)

        await playback.load(episode: ending, startPlaying: true)
        try await waitFor("the queue to advance") { playback.currentEpisode == next }
        try await waitFor("the failed item to stop") { !playback.isPlaying }
        #expect(playback.position == 5)

        try writeSilence(seconds: 20, to: second)
        playback.play()
        try await waitFor("the retried item to report its position") { playback.position != 5 }
        #expect(playback.position > 4)
        try await waitFor("the retried item to play on") { playback.position > 6 }
        #expect(playback.isPlaying)
        #expect(playback.position < 15)
    }

    @Test func aSeekAfterTheItemFailedIsWhereTheRetryStarts() async throws {
        let url = fixtureURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .off
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        await playback.load(episode: Episode(title: "A", audioURL: url, duration: 20), startPlaying: true)
        try await waitFor("the failed item to stop") { !playback.isPlaying }

        await playback.seek(to: 10)
        try writeSilence(seconds: 20, to: url)
        playback.play()
        try await waitFor("the retried item to report its position") { playback.position != 10 }
        #expect(playback.position > 9)
        try await waitFor("the retried item to play on") { playback.position > 11 }
    }

    @Test func aRetryPlaysTheDownloadThatFinishedAfterTheStreamFailed() async {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        let remote = URL(string: "https://example.com/a.mp3")
        let downloaded = URL(fileURLWithPath: "/tmp/a.mp3")
        var isDownloaded = false
        playback.resolveAudioURL = { isDownloaded ? downloaded : $0.audioURL }
        await playback.load(episode: Episode(title: "A", audioURL: remote, duration: 100), startPlaying: true)
        await engine.simulateTimeUpdate(30)
        await engine.simulateItemFailed()
        #expect(!playback.isPlaying)

        isDownloaded = true
        playback.play()
        #expect(engine.loadedURLs.last == downloaded)
        #expect(engine.loadedStartPositions.last == 30)
        #expect(playback.isPlaying)
    }

    @Test(arguments: [(30.8, 30.8), (0, 30), (nil, 30), (.nan, 30)] as [(TimeInterval?, TimeInterval)])
    func aRetryStartsWhereTheItemStoppedNotAtTheLastTimeUpdate(stoppedAt: TimeInterval?, expected: TimeInterval) async {
        let engine = FakePlayerEngine()
        let progress = FakeProgressStore()
        let playback = Playback(engine: engine, progressStore: progress, queueSource: FakeQueueSource())
        let episode = Episode(title: "A", audioURL: URL(string: "https://example.com/a.mp3"), duration: 100)
        await playback.load(episode: episode, startPlaying: true)
        await engine.simulateTimeUpdate(30)
        await engine.simulateItemFailed(at: stoppedAt)
        #expect(await progress.loadProgress(for: episode.id)?.position == expected)

        playback.play()
        #expect(engine.loadedStartPositions.last == expected)

        await engine.simulateItemFailed(at: stoppedAt)
        await playback.seek(to: 12)
        playback.play()
        #expect(engine.loadedStartPositions.last == 12)
    }

    @Test func anInterruptionEndingResumesAnOrdinaryItemButNotAFailedOne() async {
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        await playback.load(
            episode: Episode(title: "A", audioURL: URL(string: "https://example.com/a.mp3"), duration: 100), startPlaying: true
        )
        await playback.pause()
        playback.resumeAfterInterruption()
        #expect(playback.isPlaying)
        #expect(engine.loadedURLs.count == 1)

        await playback.pause()
        await engine.simulateItemFailed()
        playback.resumeAfterInterruption()
        #expect(!playback.isPlaying)
        #expect(!engine.isPlaying)
        #expect(engine.loadedURLs.count == 1)

        playback.play()
        #expect(playback.isPlaying)
        #expect(engine.loadedURLs.count == 2)
    }

    @Test func aStreamThatBreaksPartwayStopsAndPlayResumesFromThere() async throws {
        let url = fixtureURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence(seconds: 60, to: url)
        let engine = AVPlayerEngine()
        defer { engine.pause() }
        engine.volumeBoost = .off
        let playback = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        await playback.load(episode: Episode(title: "A", audioURL: url), startPlaying: true)
        await playback.seek(to: 8)
        try await waitFor("playback to pass the seek") { playback.position > 9 }

        let broken = try #require(engine.currentItem)
        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: broken)
        try await waitFor("the broken item to stop") { !playback.isPlaying }
        let stoppedAt = playback.position

        playback.play()
        try await waitFor("the retried item to report its position") { playback.position != stoppedAt }
        #expect(abs(playback.position - stoppedAt) < 2)
        try await waitFor("the retried item to play on") { playback.position > stoppedAt + 1 }
        #expect(engine.currentItem !== broken)
        #expect(playback.position < 18)
    }

    private func waitFor(_ what: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(predicate(), "Timed out waiting for \(what)")
    }

    private func fixtureURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
    }

    private func writeSilence(seconds: Int, to url: URL) throws {
        let byteCount = 8_000 * seconds * 2
        var data = Data()
        func text(_ field: String) { data.append(contentsOf: field.utf8) }
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + byteCount); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(8_000); u32(16_000); u16(2); u16(16)
        text("data"); u32(byteCount)
        data.append(Data(count: byteCount))
        try data.write(to: url)
    }
}
