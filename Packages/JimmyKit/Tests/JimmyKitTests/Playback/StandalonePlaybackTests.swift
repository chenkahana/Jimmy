import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct StandalonePlaybackTests {
    @Test func playRestoreAndFinishDoNotChangeStoreQueueOrSubscriptions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("store.sqlite").path
        let store = try Store(path: path)
        let show = try await store.subscribe(feedURL: URL(string: "https://example.test/feed")!,
                                             parsed: ParsedFeed(podcast: .init(title: "Followed show"), episodes: []))
        let a1 = Episode(podcastID: show.id, title: "A1", audioURL: URL(string: "https://example.test/a1.mp3"))
        let a2 = Episode(podcastID: show.id, title: "A2")
        try await store.addLocalEpisode(a1, to: show)
        try await store.addLocalEpisode(a2, to: show)
        try await store.enqueue(a1.id, at: 1)
        try await store.enqueue(a2.id, at: 2)

        var privatePosition: TimeInterval = 0
        let preview = Episode(title: "Unfollowed preview")
        let file = directory.appendingPathComponent("verified.mp3")
        let ordinarySource = StorePlaybackSource(store: store)
        let engine = FakePlayerEngine()
        let player = Playback(engine: engine, progressStore: ordinarySource, queueSource: ordinarySource)
        await player.load(episode: a1, startPlaying: true)
        let started = await player.loadStandalone(episode: preview, file: file, position: 0, startPlaying: true) {
            privatePosition = $0
        }
        #expect(started)
        #expect(engine.loadedURLs.last == file)
        #expect(engine.playCallCount == 2)
        #expect(player.isStandalone)
        await player.seek(to: 34)
        await player.flush()
        #expect(privatePosition == 34)
        #expect(try await store.queue().map(\.id) == [a1.id, a2.id])
        #expect(try await store.podcasts().map(\.id) == [show.id])

        let reopened = try Store(path: path)
        let source = StorePlaybackSource(store: reopened)
        let freshEngine = FakePlayerEngine()
        let restoredPlayer = Playback(engine: freshEngine, progressStore: source, queueSource: source)
        let restored = await restoredPlayer.loadStandalone(
            episode: preview, file: file, position: privatePosition, startPlaying: false
        ) { privatePosition = $0 }
        #expect(restored)
        #expect(restoredPlayer.currentEpisode?.id == preview.id)
        #expect(!restoredPlayer.isPlaying)
        #expect(freshEngine.loadedStartPositions == [34])
        restoredPlayer.play()
        await restoredPlayer.advanceToNextEpisode()
        await freshEngine.simulateEndOfItem()
        #expect(freshEngine.loadedURLs == [file])
        #expect(privatePosition == 0)
        #expect(try await reopened.queue().map(\.id) == [a1.id, a2.id])
        #expect(try await reopened.podcasts().map(\.id) == [show.id])
        #expect(try await reopened.episode(id: preview.id) == nil)
        #expect(try await reopened.progress(for: preview.id) == nil)

        await restoredPlayer.load(episode: a1, startPlaying: true)
        #expect(!restoredPlayer.isStandalone)
        await freshEngine.simulateEndOfItem()
        #expect(try await reopened.queue().map(\.id) == [a2.id])
    }

    @Test func supersededPreviewDoesNotReplaceOrdinaryPlayback() async {
        let engine = FakePlayerEngine()
        let player = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        let normal = Episode(title: "Current", audioURL: URL(string: "https://example.test/a.mp3"))
        await player.load(episode: normal, startPlaying: true)
        let loaded = await player.loadStandalone(
            episode: Episode(title: "Preview"), file: URL(fileURLWithPath: "/tmp/preview.mp3"),
            position: 0, startPlaying: true, canCommit: { false }
        ) { _ in }
        #expect(!loaded)
        #expect(player.currentEpisode == normal)
        #expect(!player.isStandalone)
        #expect(engine.playCallCount == 1)
    }

    @Test func unplayableLibraryLoadLeavesThePreviewItsOwnPaused() async {
        let engine = FakePlayerEngine()
        let player = Playback(engine: engine, progressStore: FakeProgressStore(), queueSource: FakeQueueSource())
        let preview = Episode(title: "Preview")
        await player.loadStandalone(
            episode: preview, file: URL(fileURLWithPath: "/tmp/preview.mp3"), position: 0, startPlaying: true
        ) { _ in }

        let installed = await player.load(episode: Episode(title: "No audio", audioURL: nil), startPlaying: true)

        #expect(!installed)
        #expect(player.isStandalone)
        #expect(player.currentEpisode == preview)
        #expect(!player.isPlaying)
        #expect(!engine.isPlaying)
    }
}
