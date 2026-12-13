import Foundation
import GRDB
import Testing
@testable import JimmyKit

@MainActor
struct QueuePreviewRetentionTests {
    private struct Fixture {
        let root: URL
        let original: URL
        let copy: URL
        let a: Podcast
        let a1: Episode
        let a2: Episode
        let c: Podcast
        let c1: Episode
    }

    private func fixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CK248-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("v26.sqlite")
        let copy = root.appendingPathComponent("under-test.sqlite")
        let aURL = URL(string: "https://fixture.invalid/a.xml")!
        let cURL = URL(string: "https://fixture.invalid/c.xml")!
        let a = Podcast(id: FeedIDs.generatePodcastID(from: aURL), title: "A", cleanTitle: "A", author: "Fixture", feedURL: aURL)
        let c = Podcast(id: FeedIDs.generatePodcastID(from: cURL), title: "C", cleanTitle: "C", author: "Fixture", feedURL: cURL)
        let sharedAudio = root.appendingPathComponent("known-tone.wav")
        // Three seconds of mono 8 kHz PCM, independent of the network or any user files.
        var wav = Data()
        func ascii(_ value: String) { wav.append(contentsOf: value.utf8) }
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
        }
        let samples = 24_000
        ascii("RIFF"); append(UInt32(36 + samples * 2)); ascii("WAVEfmt ")
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(8_000))
        append(UInt32(16_000)); append(UInt16(2)); append(UInt16(16)); ascii("data"); append(UInt32(samples * 2))
        for i in 0..<samples { append(Int16(sin(Double(i) * .pi * 2 * 440 / 8_000) * 7_000)) }
        try wav.write(to: sharedAudio)
        let legacyID = FeedIDs.generateEpisodeID(feedURL: aURL, audioURL: sharedAudio, title: "A1", publishedDate: nil)
        let a1 = Episode(id: legacyID, podcastID: a.id, title: "A1", audioURL: sharedAudio, duration: 3)
        let a2 = Episode(podcastID: a.id, title: "A2", audioURL: URL(string: "https://fixture.invalid/a2.mp3"))
        // Simulate the production RSS parser giving two feeds' identical enclosures the same UUID.
        let c1 = Episode(id: legacyID, podcastID: c.id, title: "C1", audioURL: sharedAudio, duration: 3)
        let raw = try DatabaseQueue(path: original.path)
        var migrator = DatabaseMigrator()
        LegacyMigrations.register(on: &migrator)
        Migrations.register(on: &migrator, legacy: nil)
        try migrator.migrate(raw, upTo: "v26_audio_analysis")
        try raw.write { db in
            try a.insert(db)
            try a1.insert(db)
            try a2.insert(db)
            try QueueEntry(episodeID: a1.id, position: 1).insert(db)
            try QueueEntry(episodeID: a2.id, position: 2).insert(db)
        }
        try raw.close()
        try FileManager.default.copyItem(at: original, to: copy)
        return Fixture(root: root, original: original, copy: copy, a: a, a1: a1, a2: a2, c: c, c1: c1)
    }

    @Test func copiedV26ConcurrentAppendReopenFollowUnfollowAndUndo() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        var store = try Store(path: f.copy.path)
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id])
        #expect(try await store.podcasts().map(\.id) == [f.a.id])

        let source = StorePlaybackSource(store: store)
        let engine = FakePlayerEngine()
        let playback = Playback(engine: engine, progressStore: source, queueSource: source)
        await playback.load(episode: f.a1, startPlaying: true)
        let activeStore = store
        let ep = f.c1, show = f.c
        let results = try await withThrowingTaskGroup(of: PreviewQueueResult.self) { group in
            for _ in 0..<12 {
                group.addTask { try await activeStore.appendPreviewEpisode(ep, from: show) }
            }
            var results: [PreviewQueueResult] = []
            for try await result in group { results.append(result) }
            return results
        }
        let appended = results.compactMap { result -> UUID? in
            if case .appended(let id) = result { return id }
            return nil
        }
        let retained = try #require(appended.first)
        #expect(appended == [retained])
        #expect(results.filter { $0 == .alreadyQueued(retained) }.count == 11)
        #expect(retained != f.a1.id)
        #expect(playback.currentEpisode?.id == f.a1.id)
        #expect(engine.playCallCount == 1)
        #expect(try await store.podcasts().map(\.id) == [f.a.id])
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id, retained])
        #expect(try await store.downloads().isEmpty)
        #expect(try await store.episodeCount(matching: .recentlyAdded) == 2)
        #expect(try await store.episodeCount(matching: .unplayed) == 2)
        #expect(try await store.episodes(matching: .recentlyAdded).contains { $0.episode.id == retained } == false)
        #expect(try await store.episodes(matching: .unplayed).contains { $0.episode.id == retained } == false)
        #expect(try await store.progress(for: retained) == nil)
        try await store.setAutoAddToQueue(true, podcastID: f.c.id)
        let cFlags = try await store.pool.read { db in try Podcast.fetchOne(db, key: show.id.uuidString) }
        #expect(cFlags?.notificationsEnabled == false && cFlags?.autoAddToQueue == false && cFlags?.lastFetched == nil)
        let remote = ParsedFeed(podcast: .init(title: "Followed C"), episodes: [f.c1])
        let strayRefresh = FeedRefreshOutcome(podcastID: f.c.id, result: .success(.updated(remote, etag: "ignored", lastModified: nil)))
        #expect(try await store.apply(strayRefresh).isEmpty)

        // Reopen via a second Store/Playback source and pick C as Queue does.
        store = try Store(path: f.copy.path)
        let queue = try await store.queue()
        let picked = try #require(queue.last)
        #expect(picked.id == retained && picked.title == "C1" && picked.audioURL == f.c1.audioURL)
        let reopenedSource = StorePlaybackSource(store: store)
        let reloaded = FakePlayerEngine()
        let relaunched = Playback(engine: reloaded, progressStore: reopenedSource, queueSource: reopenedSource)
        #expect(await reopenedSource.episode(after: f.a2.id)?.id == retained)
        await relaunched.load(episode: picked, startPlaying: true)
        let knownURL = try #require(f.c1.audioURL)
        #expect(reloaded.loadedURLs == [knownURL] && reloaded.playCallCount == 1)

        // Existing Remove and positional Undo operate against the same retained record.
        try await store.dequeue(retained)
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id])
        #expect(try await store.episode(id: retained) != nil)
        try await store.enqueue(retained, at: 3)
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id, retained])
        try await store.saveProgress(Progress(episodeID: retained, position: 1.25))
        try await store.saveDownload(Download(episodeID: retained, relativePath: "Downloads/c.wav", state: .done))
        // A trailing-slash alias is another spelling of C, not another subscription.
        var followURL = f.c.feedURL
        followURL.appendPathComponent("")
        let followed = try await store.subscribe(feedURL: followURL, parsed: remote)
        #expect(followed.id == f.c.id)
        #expect(try await store.episodes(podcastID: followed.id).map(\.id) == [retained])
        #expect(try await store.appendPreviewEpisode(f.c1, from: f.c) == .alreadyQueued(retained))
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id, retained])
        #expect(try await store.progress(for: retained)?.position == 1.25)
        #expect(try await store.downloads().map(\.episodeID) == [retained])

        try await store.unsubscribe(f.c.id)
        #expect(try await store.podcasts().map(\.id) == [f.a.id])
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id, retained])
        #expect(try await store.progress(for: retained)?.position == 1.25)
        try await store.unsubscribe(f.a.id)
        #expect(try await store.episode(id: f.a1.id) == nil)
        #expect(try await store.queue().map(\.id) == [retained])
        let original = try DatabaseQueue(path: f.original.path)
        let originalMigrations = try await original.read {
            try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations")
        }
        #expect(originalMigrations.contains("v27_queue_retention") == false)
    }

    @Test func restoringFollowedBackupPromotesQueueOnlySourceWithoutDuplicatingEnclosure() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = try Store(path: f.copy.path)
        let external = try Store(path: f.root.appendingPathComponent("backup-source.sqlite").path)
        let appended = try await store.appendPreviewEpisode(f.c1, from: f.c)
        guard case .appended(let retainedID) = appended else {
            Issue.record("Expected a newly retained queue entry")
            return
        }
        let queueBefore = try await store.queue().map(\.id)
        #expect(queueBefore == [f.a1.id, f.a2.id, retainedID])
        #expect(try await store.podcasts().map(\.id) == [f.a.id])
        try await store.saveProgress(Progress(episodeID: f.a1.id, position: 0.75))
        try await store.saveDownload(Download(episodeID: retainedID, relativePath: "Downloads/c.wav", state: .done))

        // The other installation follows this same feed ID, but uses the legacy enclosure ID
        // which is owned by a different feed on the target installation.
        var incoming = f.c1
        incoming.title = "Backup metadata for C1"
        let remote = ParsedFeed(podcast: .init(title: "Followed C"), episodes: [incoming])
        let followed = try await external.subscribe(feedURL: f.c.feedURL, parsed: remote)
        let backupEpisodes = try await external.episodes(podcastID: followed.id)
        let backupEpisode = try #require(backupEpisodes.first)
        #expect(followed.id == f.c.id)
        #expect(backupEpisode.id == f.a1.id)
        #expect(backupEpisode.id != retainedID)
        let backupProgress = Progress(episodeID: backupEpisode.id, position: 1.75)
        let backupBookmark = Bookmark(episodeID: backupEpisode.id, timestamp: 1.25, note: "From backup")

        // A second import must still reconcile IDs after the first cleared queue_only_sources.
        for _ in 0..<2 {
            try await store.restore(podcasts: [followed], episodes: backupEpisodes,
                                    progress: [backupProgress], bookmarks: [backupBookmark])
            #expect(Set(try await store.podcasts().map(\.id)) == Set([f.a.id, f.c.id]))
            #expect(try await store.queue().map(\.id) == queueBefore)
            let episodes = try await store.episodes(podcastID: f.c.id)
            #expect(episodes.map(\.id) == [retainedID])
            #expect(episodes.first?.title == f.c1.title)
        }
        #expect(try await store.episode(id: f.a1.id)?.podcastID == f.a.id)
        #expect(try await store.progress(for: f.a1.id)?.position == 0.75)
        #expect(try await store.progress(for: retainedID)?.position == 1.75)
        let bookmarks = try await store.bookmarks(for: retainedID)
        #expect(bookmarks.map(\.id) == [backupBookmark.id])
        #expect(try await store.downloads().map(\.episodeID) == [retainedID])
        let raw = try await store.pool.read { db in
            try QueueEntry.fetchOne(db, key: retainedID.uuidString)
        }
        #expect(raw?.position == 3)

        // Run the actual Store refresh gate without external network, not just a raw flag check.
        let newEpisode = Episode(podcastID: f.c.id, title: "C2", audioURL: URL(string: "https://fixture.invalid/c2.wav"))
        let result = FeedRefreshOutcome(podcastID: f.c.id, result: .success(.updated(
            ParsedFeed(podcast: .init(title: "Refreshed C"), episodes: [incoming, newEpisode]),
            etag: "proof-restore", lastModified: nil
        )))
        #expect(try await store.apply(result) == [newEpisode.id])
        let overlap = incoming.audioURL
        #expect(try await store.episodes(podcastID: f.c.id).filter { $0.audioURL == overlap }.map(\.id) == [retainedID])
        try await store.unsubscribe(f.c.id)
        // Original explicit retention survives restore and a later Unfollow.
        #expect(try await store.queue().map(\.id) == queueBefore)
    }

    @Test func failedQueueInsertRollsBackSourceEpisodeAndMarker() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = try Store(path: f.copy.path)
        try await store.pool.write { db in
            try db.execute(sql: """
                CREATE TRIGGER inject_queue_failure BEFORE INSERT ON queue
                BEGIN SELECT RAISE(ABORT, 'CK-248 injected queue failure'); END
                """)
        }
        do {
            _ = try await store.appendPreviewEpisode(f.c1, from: f.c)
            Issue.record("Append should throw, not report success")
        } catch {
            #expect(String(describing: error).contains("CK-248 injected queue failure"))
        }
        #expect(try await store.queue().map(\.id) == [f.a1.id, f.a2.id])
        let counts = try await store.pool.read { db in
            try ["podcasts", "episodes", "queue_only_sources", "queue_retained_episodes"].map {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1
            }
        }
        #expect(counts == [1, 2, 0, 0])
    }
}
