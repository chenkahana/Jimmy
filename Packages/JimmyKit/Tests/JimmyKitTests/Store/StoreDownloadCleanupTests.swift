import Foundation
import GRDB
import Testing
@testable import JimmyKit

struct StoreDownloadCleanupTests {
    private func makeStore() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-download-cleanup-\(UUID().uuidString).sqlite").path)
    }

    private func follow(_ name: String, episodes: Int, in store: Store) async throws -> (Podcast, [UUID]) {
        let feedURL = try #require(URL(string: "https://example.com/\(name).xml"))
        let parsed = ParsedFeed(podcast: .init(title: name), episodes: (0..<episodes).map {
            Episode(title: "\(name) \($0)", audioURL: URL(string: "https://example.com/\(name)/\($0).mp3"))
        })
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        return (podcast, try await store.episodes(podcastID: podcast.id).map(\.id))
    }

    private func done(_ episodeID: UUID) -> Download {
        Download(episodeID: episodeID, relativePath: "Downloads/\(episodeID.uuidString).mp3", state: .done)
    }

    // MARK: - unsubscribe

    @Test func unsubscribeReturnsOnlyTheEpisodesItDeleted() async throws {
        let store = try makeStore()
        let source = Podcast(title: "A", cleanTitle: "A", author: "", feedURL: URL(string: "https://example.com/a.xml")!)
        let queued = Episode(title: "A 0", audioURL: URL(string: "https://example.com/a/0.mp3"))
        guard case .appended(let retained) = try await store.appendPreviewEpisode(queued, from: source) else {
            Issue.record("expected the preview to be queued")
            return
        }
        let (podcast, ids) = try await follow("a", episodes: 3, in: store)
        #expect(ids.contains(retained))
        for id in ids { try await store.saveDownload(done(id)) }

        let deleted = try await store.unsubscribe(podcast.id)

        #expect(Set(deleted) == Set(ids).subtracting([retained]))
        #expect(deleted.count == 2)
        #expect(try await store.downloads().map(\.episodeID) == [retained])
        // Now only a Queue source, so there is nothing left to unfollow.
        #expect(try await store.unsubscribe(podcast.id).isEmpty)
    }

    // MARK: - episodesGoneFromLibrary

    @Test func onlyMissingEpisodesAreGone() async throws {
        let store = try makeStore()
        let (_, ids) = try await follow("a", episodes: 2, in: store)
        let missing = UUID()
        #expect(try await store.episodesGoneFromLibrary(among: [ids[0], missing]) == [missing])
    }

    @Test func anEmptyLibraryProvesNothing() async throws {
        #expect(try await makeStore().episodesGoneFromLibrary(among: [UUID()]).isEmpty)
    }

    @Test func aShowStillWaitingForItsEpisodesProvesNothing() async throws {
        let store = try makeStore()
        _ = try await follow("a", episodes: 1, in: store)
        _ = try await follow("b", episodes: 0, in: store)
        #expect(try await store.episodesGoneFromLibrary(among: [UUID()]).isEmpty)
    }

    @Test func anIDStoredInLowercaseStillCounts() async throws {
        let store = try makeStore()
        let (podcast, _) = try await follow("a", episodes: 1, in: store)
        let id = UUID()
        try await store.pool.write { db in
            try db.execute(sql: "INSERT INTO episodes (id, podcastID, title) VALUES (?, ?, 'E')",
                           arguments: [id.uuidString.lowercased(), podcast.id.uuidString])
        }
        #expect(try await store.episodesGoneFromLibrary(among: [id]).isEmpty)
    }

    @Test func anUnreadableIDThrowsRatherThanMissing() async throws {
        let store = try makeStore()
        let (podcast, _) = try await follow("a", episodes: 1, in: store)
        try await store.pool.write { db in
            try db.execute(sql: "INSERT INTO episodes (id, podcastID, title) VALUES ('broken', ?, 'E')",
                           arguments: [podcast.id.uuidString])
        }
        await #expect(throws: StoreError.self) { try await store.episodesGoneFromLibrary(among: [UUID()]) }
    }

    // MARK: - Failure reason

    @Test func theReasonIsSavedClearedAndToleratesUnknownValues() async throws {
        let store = try makeStore()
        let (_, ids) = try await follow("a", episodes: 1, in: store)
        var record = done(ids[0])
        record.state = .failed
        record.failure = .noSpace
        try await store.saveDownload(record)
        #expect(try await store.downloads().first?.failure == .noSpace)

        try await store.pool.write { try $0.execute(sql: "UPDATE downloads SET failureReason = 'from the future'") }
        #expect(try await store.downloads().first?.failure == .other)

        try await store.saveDownload(done(ids[0]))
        let cleared = try #require(try await store.downloads().first)
        #expect(cleared.failure == nil && cleared.state == .done)
    }

    @Test func upgradingKeepsDownloadsFromBeforeReasonsWereStored() async throws {
        let store = try makeStore()
        let (_, ids) = try await follow("a", episodes: 1, in: store)
        try await store.pool.write { db in
            try db.execute(sql: """
                ALTER TABLE downloads DROP COLUMN failureReason;
                DELETE FROM grdb_migrations WHERE identifier = 'v33_download_failure_reason';
                """)
            try db.execute(sql: "INSERT INTO downloads (episodeID, relativePath, state) VALUES (?, 'Downloads/x.mp3', 'failed')",
                           arguments: [ids[0].uuidString])
        }

        let upgraded = try #require(try await Store(path: store.testOnlyPath).downloads().first)

        #expect(upgraded.episodeID == ids[0] && upgraded.state == .failed && upgraded.failure == nil)
    }
}
