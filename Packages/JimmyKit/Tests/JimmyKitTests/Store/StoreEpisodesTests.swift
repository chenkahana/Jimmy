import Foundation
import GRDB
import Testing
@testable import JimmyKit

/// `Store`'s episode-detail surface: `episode(id:)`, `observeEpisodes(podcastID:)`,
/// `markPlayed`/`markUnplayed`, bookmarks, transcripts, and chapters — podcast detail, episode
/// rows, and episode detail's entire read/write path onto the database.
struct StoreEpisodesTests {
    private func makeStore() throws -> (store: Store, path: String) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-episodes-\(UUID().uuidString).sqlite")
            .path
        return (try Store(path: path), path)
    }

    private func parseFixture(_ filename: String, feedURL: URL) throws -> ParsedFeed {
        let data = try FeedFixtures.data(filename)
        let podcastID = FeedIDs.generatePodcastID(from: feedURL)
        return try FeedParser.parse(data: data, podcastID: podcastID, feedURL: feedURL)
    }

    private func subscribeFixture(_ store: Store) async throws -> (podcastID: UUID, episodeIDs: [UUID]) {
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        let episodes = try await store.episodes(podcastID: podcast.id)
        return (podcast.id, episodes.map(\.id))
    }

    // MARK: - episode(id:)

    @Test func episodeByIDReturnsTheStoredEpisode() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)

        let episode = try await store.episode(id: episodeIDs[0])
        #expect(episode?.id == episodeIDs[0])
    }

    @Test func episodeByIDReturnsNilWhenItDoesNotExist() async throws {
        let (store, _) = try makeStore()
        let episode = try await store.episode(id: UUID())
        #expect(episode == nil)
    }

    // MARK: - observeEpisodes

    @Test func observeQueueItemsReturnsOnlyQueuedEpisodesInQueueOrderWithProgress() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        try await store.enqueue(episodeIDs[1], at: 1)
        try await store.enqueue(episodeIDs[0], at: 2)
        try await store.saveProgress(Progress(episodeID: episodeIDs[0], position: 30, duration: 300, isFinished: false))

        var iterator = store.observeQueueItems().makeAsyncIterator()
        let items = try #require(try await iterator.next())

        #expect(items.map(\.episode.id) == [episodeIDs[1], episodeIDs[0]])
        #expect(items.allSatisfy { $0.isQueued })
        #expect(items[1].progress?.position == 30)
    }

    @Test func queueArtworkObservationIncludesFollowedAndUnfollowedOwnersWithoutPromotingThem() async throws {
        let (store, _) = try makeStore()
        let aArt = URL(string: "https://fixture.invalid/a-cover.png")!
        let bArt = URL(string: "https://fixture.invalid/b-cover.png")!
        let a = Podcast(title: "Followed A", cleanTitle: "Followed A", author: "Fixture",
                        feedURL: URL(string: "https://fixture.invalid/a.xml")!, artworkURL: aArt)
        let b = Podcast(title: "Queue-only B", cleanTitle: "Queue-only B", author: "Fixture",
                        feedURL: URL(string: "https://fixture.invalid/b.xml")!)
        let a1 = Episode(podcastID: a.id, title: "Followed Up Next")
        let c = Podcast(title: "No Artwork C", cleanTitle: "No Artwork C", author: "Fixture",
                        feedURL: URL(string: "https://fixture.invalid/c.xml")!)
        let neutral = Episode(podcastID: c.id, title: "Neither Candidate")
        let b1 = Episode(title: "Queue-only Up Next", audioURL: URL(string: "https://fixture.invalid/b.mp3"))
        try await store.restore(podcasts: [a, c], episodes: [a1, neutral], progress: [], bookmarks: [])
        try await store.enqueue(a1.id, at: 1)
        guard case let .appended(retainedID) = try await store.appendPreviewEpisode(b1, from: b) else {
            Issue.record("Expected the raw preview to be retained in Queue")
            return
        }
        try await store.enqueue(neutral.id, at: 3)

        var iterator = store.observeQueueItems().makeAsyncIterator()
        let before = try #require(try await iterator.next())
        #expect(before.map(\.id) == [a1.id, retainedID, neutral.id])
        #expect(before.map(\.queueOwnerArtworkURL) == [aArt, nil, nil])
        let retainedOwner = try #require(before[1].episode.podcastID)

        // Owner metadata can arrive later without following or changing the stored episode.
        try await store.pool.write { db in
            try db.execute(sql: "UPDATE podcasts SET artworkURL = ? WHERE id = ?",
                           arguments: [bArt.absoluteString, retainedOwner.uuidString])
        }
        let after = try #require(try await iterator.next())
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.queueOwnerArtworkURL) == [aArt, bArt, nil])
        #expect(after.allSatisfy { $0.episode.artworkURL == nil && $0.progress == nil && $0.isQueued })
        #expect(try await store.queue().map(\.id) == [a1.id, retainedID, neutral.id])
        #expect(Set(try await store.podcasts().map(\.id)) == [a.id, c.id])
        var library = store.observeEpisodes(podcastID: nil).makeAsyncIterator()
        let libraryRows = try #require(try await library.next())
        #expect(!libraryRows.contains { $0.id == retainedID })
        #expect(libraryRows.allSatisfy { $0.queueOwnerArtworkURL == nil })
    }

    @Test func ownerArtworkIsTheEpisodesOwnStoredShowEvenWhenTitlesMatchOrItIsQueueOnly() async throws {
        let (store, _) = try makeStore()
        let followedArt = URL(string: "https://fixture.invalid/followed.png")!
        let queueOnlyArt = URL(string: "https://fixture.invalid/queue-only.png")!
        // Two feeds with the same name: only the stored owner decides which cover belongs.
        let followed = Podcast(title: "Conan", cleanTitle: "Conan", author: "Fixture",
                               feedURL: URL(string: "https://fixture.invalid/conan-a.xml")!, artworkURL: followedArt)
        let queueOnly = Podcast(title: "Conan", cleanTitle: "Conan", author: "Fixture",
                                feedURL: URL(string: "https://fixture.invalid/conan-b.xml")!, artworkURL: queueOnlyArt)
        let followedEpisode = Episode(podcastID: followed.id, title: "Followed")
        try await store.restore(podcasts: [followed], episodes: [followedEpisode], progress: [], bookmarks: [])
        let preview = Episode(title: "Queue only", audioURL: URL(string: "https://fixture.invalid/b.mp3"))
        guard case let .appended(retainedID) = try await store.appendPreviewEpisode(preview, from: queueOnly) else {
            Issue.record("Expected the preview to be retained in Queue")
            return
        }

        #expect(try await store.podcasts().map(\.id) == [followed.id])
        #expect(try await store.ownerArtworkURL(episodeID: followedEpisode.id) == followedArt)
        #expect(try await store.ownerArtworkURL(episodeID: retainedID) == queueOnlyArt)
        #expect(try await store.ownerArtworkURL(episodeID: UUID()) == nil)
    }

    @Test func observeEpisodesJoinsProgressQueueAndDownloadState() async throws {
        let (store, _) = try makeStore()
        let (podcastID, episodeIDs) = try await subscribeFixture(store)
        let firstID = episodeIDs[0]

        try await store.saveProgress(Progress(episodeID: firstID, position: 12, duration: 300, isFinished: false))
        try await store.enqueue(firstID, at: 1)
        try await store.saveDownload(Download(episodeID: firstID, relativePath: "Downloads/\(firstID).mp3", state: .done))

        var iterator = store.observeEpisodes(podcastID: podcastID).makeAsyncIterator()
        let items = try await iterator.next()

        let firstItem = items?.first { $0.episode.id == firstID }
        #expect(firstItem?.progress?.position == 12)
        #expect(firstItem?.isQueued == true)
        #expect(firstItem?.downloadState == .done)

        let secondItem = items?.first { $0.episode.id == episodeIDs[1] }
        #expect(secondItem?.progress == nil)
        #expect(secondItem?.isQueued == false)
        #expect(secondItem?.downloadState == nil)
    }

    @Test func observeEpisodesWithNilPodcastIDReturnsEveryEpisodeAcrossTheLibrary() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)

        let secondFeedURL = URL(string: "https://example.com/other.xml")!
        let secondParsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: secondFeedURL)
        let secondPodcast = try await store.subscribe(feedURL: secondFeedURL, parsed: secondParsed)
        let secondEpisodeIDs = try await store.episodes(podcastID: secondPodcast.id).map(\.id)

        var iterator = store.observeEpisodes(podcastID: nil).makeAsyncIterator()
        let items = try await iterator.next()

        let allIDs = Set(items?.map(\.episode.id) ?? [])
        #expect(allIDs == Set(episodeIDs + secondEpisodeIDs))
    }

    // MARK: - Seen badges

    @Test func markingAnEpisodeSeenPersistsWithoutChangingPlaybackQueueOrOtherBadges() async throws {
        let (store, path) = try makeStore()
        let (podcastID, episodeIDs) = try await subscribeFixture(store)
        let seen = episodeIDs[0]
        let unseen = episodeIDs[1]
        try await store.enqueue(seen, at: 1)
        try await store.saveProgress(Progress(episodeID: unseen, position: 30, duration: 300, isFinished: false))
        let unseenProgress = try await store.progress(for: unseen)

        var iterator = store.observeEpisodes(podcastID: podcastID).makeAsyncIterator()
        let initial = try #require(try await iterator.next())
        #expect(initial.allSatisfy { $0.episode.isNew })

        try await store.markEpisodeSeen(seen, podcastID: podcastID)
        let updated = try #require(try await iterator.next())
        #expect(updated.first { $0.id == seen }?.episode.isNew == false)
        #expect(updated.first { $0.id == unseen }?.episode.isNew == true)
        try await store.markEpisodeSeen(seen, podcastID: podcastID) // Idempotent.
        try await store.markEpisodeSeen(UUID(), podcastID: podcastID) // Deletion while a row is visible is safe.
        try await store.markUnplayed(unseen)

        let reopened = try Store(path: path)
        #expect(try await reopened.episode(id: seen)?.isNew == false)
        #expect(try await reopened.episode(id: unseen)?.isNew == true)
        #expect(try await reopened.progress(for: seen) == nil)
        #expect(try await reopened.progress(for: unseen)?.position == unseenProgress?.position)
        #expect(try await reopened.progress(for: unseen)?.isFinished == false)
        #expect(try await reopened.queue().map(\.id) == [seen])
    }

    @Test func refreshingAFeedKeepsSeenEpisodesSeenAndBadgesOnlyNewArrivals() async throws {
        let (store, _) = try makeStore()
        let (podcastID, episodeIDs) = try await subscribeFixture(store)
        let seen = episodeIDs[0]
        let unseen = episodeIDs[1]
        try await store.markEpisodeSeen(seen, podcastID: podcastID)

        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        var refreshed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let later = Episode(
            podcastID: podcastID, title: "Later", audioURL: URL(string: "https://example.com/new.mp3"),
            publishedDate: Date()
        )
        refreshed.episodes.append(later)
        let added = try await store.apply(FeedRefreshOutcome(
            podcastID: podcastID, result: .success(.updated(refreshed, etag: nil, lastModified: nil))
        ))
        #expect(added == [later.id])
        #expect(try await store.episode(id: seen)?.isNew == false)
        #expect(try await store.episode(id: unseen)?.isNew == true)
        #expect(try await store.episode(id: later.id)?.isNew == true)
    }

    @Test func seenWriteRejectsAFeedCollisionAndAStaleOwnerAfterRestore() async throws {
        let (store, _) = try makeStore()
        let (originalPodcastID, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]
        var replacement = try #require(try await store.episode(id: episodeID))
        let other = Podcast(title: "Different feed", cleanTitle: "Different feed", author: "",
                            feedURL: URL(string: "https://example.com/other-feed.xml")!)

        // A preview of another feed can carry the same legacy enclosure UUID.
        try await store.markEpisodeSeen(episodeID, podcastID: other.id)
        #expect(try await store.episode(id: episodeID)?.isNew == true)

        replacement.podcastID = other.id
        try await store.restore(podcasts: [other], episodes: [replacement], progress: [], bookmarks: [])
        #expect(try await store.episode(id: episodeID)?.podcastID == other.id)
        // A delayed title visibility callback for the old detail must not write to the new row.
        try await store.markEpisodeSeen(episodeID, podcastID: originalPodcastID)
        #expect(try await store.episode(id: episodeID)?.isNew == true)
        try await store.markEpisodeSeen(episodeID, podcastID: other.id)
        #expect(try await store.episode(id: episodeID)?.isNew == false)
    }

    @Test func badgeMigrationPreservesPreviouslyHiddenBadgesOnce() async throws {
        let (store, path) = try makeStore()
        let (podcastID, episodeIDs) = try await subscribeFixture(store)
        let started = episodeIDs[0], finished = episodeIDs[1]
        let fresh = Episode(podcastID: podcastID, title: "Untouched", publishedDate: Date())
        let untouched = fresh.id
        let parsed = ParsedFeed(podcast: .init(title: "Show"), episodes: [fresh])
        try await store.apply(FeedRefreshOutcome(
            podcastID: podcastID, result: .success(.updated(parsed, etag: nil, lastModified: nil))
        ))
        try await store.saveProgress(Progress(episodeID: started, position: 30, duration: 300, isFinished: false))
        try await store.markPlayed(finished)

        // Seed the pre-upgrade data, then make the new migration pending.
        let db = try DatabaseQueue(path: path)
        try await db.write {
            try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v28_preserve_cleared_badges'")
        }
        let migrated = try Store(path: path)
        #expect(try await migrated.episode(id: started)?.isNew == false)
        #expect(try await migrated.episode(id: finished)?.isNew == false)
        #expect(try await migrated.episode(id: untouched)?.isNew == true)
        #expect(try await migrated.progress(for: finished)?.isFinished == true)

        try await migrated.markPlayed(untouched)
        let reopened = try Store(path: path)
        #expect(try await reopened.episode(id: untouched)?.isNew == true)
    }

    // MARK: - markAllEpisodesSeen

    @Test func markAllEpisodesSeenClearsNewWithoutTouchingProgressAndLaterEpisodesArriveNew() async throws {
        let (store, path) = try makeStore()
        let (podcastID, episodeIDs) = try await subscribeFixture(store)
        try await store.saveProgress(Progress(episodeID: episodeIDs[0], position: 30, duration: 300, isFinished: false))
        #expect(try await store.episodes(podcastID: podcastID).allSatisfy(\.isNew))

        let cleared = try await store.markAllEpisodesSeen()

        #expect(cleared == episodeIDs.count)
        #expect(try await store.episodes(podcastID: podcastID).allSatisfy { !$0.isNew })
        let progress = try #require(try await store.progress(for: episodeIDs[0]))
        #expect(progress.position == 30 && !progress.isFinished)
        #expect(try await store.progress(for: episodeIDs[1]) == nil)

        // Persists: a fresh connection to the same file still sees them cleared.
        let reopened = try Store(path: path)
        #expect(try await reopened.episodes(podcastID: podcastID).allSatisfy { !$0.isNew })

        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        var reparsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let later = Episode(
            podcastID: podcastID, title: "Later", audioURL: URL(string: "https://example.com/later.mp3"),
            publishedDate: Date()
        )
        reparsed.episodes.append(later)
        try await reopened.apply(FeedRefreshOutcome(
            podcastID: podcastID, result: .success(.updated(reparsed, etag: nil, lastModified: nil))
        ))

        let episodes = try await reopened.episodes(podcastID: podcastID)
        #expect(episodes.filter(\.isNew).map(\.id) == [later.id])
    }

    // MARK: - markPlayed / markUnplayed

    @Test func markPlayedCreatesProgressWhenNoneExists() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]

        try await store.markPlayed(episodeID)

        let progress = try await store.progress(for: episodeID)
        #expect(progress?.isFinished == true)
        #expect(progress?.position == 0)
    }

    @Test func markPlayedLeavesPositionUntouched() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]
        try await store.saveProgress(Progress(episodeID: episodeID, position: 123, duration: 600, isFinished: false))

        try await store.markPlayed(episodeID)

        let progress = try await store.progress(for: episodeID)
        #expect(progress?.isFinished == true)
        #expect(progress?.position == 123)
    }

    @Test func markUnplayedClearsIsFinishedButLeavesPosition() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]
        try await store.saveProgress(Progress(episodeID: episodeID, position: 600, duration: 600, isFinished: true))

        try await store.markUnplayed(episodeID)

        let progress = try await store.progress(for: episodeID)
        #expect(progress?.isFinished == false)
        #expect(progress?.position == 600)
    }

    // MARK: - Bookmarks

    @Test func addBookmarkThenListReturnsItOrderedByTimestamp() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]

        _ = try await store.addBookmark(episodeID: episodeID, timestamp: 90, note: "second")
        _ = try await store.addBookmark(episodeID: episodeID, timestamp: 10, note: "first")

        let bookmarks = try await store.bookmarks(for: episodeID)
        #expect(bookmarks.map(\.note) == ["first", "second"])
    }

    @Test func deleteBookmarkRemovesIt() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]
        let bookmark = try await store.addBookmark(episodeID: episodeID, timestamp: 42)

        try await store.deleteBookmark(bookmark.id)

        let bookmarks = try await store.bookmarks(for: episodeID)
        #expect(bookmarks.isEmpty)
    }

    // MARK: - Transcript

    @Test func saveTranscriptThenLoadRoundTrips() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]
        let segments = [TranscriptSegment(startTime: 0, endTime: 5, text: "Hello there")]
        let transcript = Transcript(
            episodeID: episodeID,
            url: URL(string: "https://example.com/transcript.json")!,
            format: .json,
            segments: segments
        )

        try await store.saveTranscript(transcript)

        let loaded = try await store.transcript(for: episodeID)
        #expect(loaded?.url == transcript.url)
        #expect(loaded?.format == .json)
        #expect(loaded?.segments == segments)
    }

    @Test func transcriptReturnsNilWhenNoneSaved() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let transcript = try await store.transcript(for: episodeIDs[0])
        #expect(transcript == nil)
    }

    // MARK: - Chapters

    @Test func saveChaptersThenLoadRoundTrips() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]
        let chapters = [
            Chapter(start: 0, title: "Intro"),
            Chapter(start: 60, title: "Main topic", url: URL(string: "https://example.com")),
        ]

        try await store.saveChapters(chapters, for: episodeID)

        let loaded = try await store.chapters(for: episodeID)
        #expect(loaded == chapters)
    }

    @Test func chaptersReturnsEmptyWhenNoneSaved() async throws {
        let (store, _) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let chapters = try await store.chapters(for: episodeIDs[0])
        #expect(chapters.isEmpty)
    }

    @Test func chaptersDecodesThePodcasting20OnDiskFieldNames() async throws {
        let (store, path) = try makeStore()
        let (_, episodeIDs) = try await subscribeFixture(store)
        let episodeID = episodeIDs[0]

        let pool = try DatabasePool(path: path)
        try await pool.write { db in
            try db.execute(
                sql: "INSERT INTO episode_details (episodeID, fullDescription, chaptersJSON) VALUES (?, '', ?)",
                arguments: [episodeID.uuidString, #"[{"startTime":30,"title":"Chapter 1","img":"https://example.com/a.png"}]"#]
            )
        }
        try pool.close()

        let chapters = try await store.chapters(for: episodeID)
        #expect(chapters == [Chapter(start: 30, title: "Chapter 1", imageURL: URL(string: "https://example.com/a.png"))])
    }
}

/// `applyImportedHistory`: an import never overwrites a progress row that changed after it read it.
struct StoreImportedHistoryTests {
    private func makeStore() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-imported-history-\(UUID().uuidString).sqlite").path)
    }

    private func subscribe(_ store: Store) async throws -> [UUID] {
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try FeedParser.parse(data: try FeedFixtures.data("04_libsyn_style_basic.xml"),
                                          podcastID: FeedIDs.generatePodcastID(from: feedURL), feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        return try await store.episodes(podcastID: podcast.id).map(\.id)
    }

    @Test func writesWhenTheRowIsStillTheOneObserved() async throws {
        let store = try makeStore()
        let ids = try await subscribe(store)
        try await store.saveProgress(Progress(episodeID: ids[1], position: 30, updatedAt: Date(timeIntervalSince1970: 0)))
        let observed = try await store.progress(for: ids[1])
        let old = Date().addingTimeInterval(-86_400)

        #expect(try await store.applyImportedHistory(.markPlayed(ids[0]), expecting: nil))
        #expect(try await store.applyImportedHistory(
            .saveProgress(Progress(episodeID: ids[1], position: 300, updatedAt: old)), expecting: observed))

        #expect(try await store.progress(for: ids[0])?.isFinished == true)
        #expect(try await store.progress(for: ids[1])?.position == 300)
    }

    /// Playback finished the episode after the import read it: it stays finished.
    @Test func keepsAnEpisodeFinishedSinceTheRead() async throws {
        let store = try makeStore()
        let ids = try await subscribe(store)
        try await store.markPlayed(ids[0])

        let wrote = try await store.applyImportedHistory(
            .saveProgress(Progress(episodeID: ids[0], position: 120, updatedAt: Date())), expecting: nil)
        #expect(!wrote)
        #expect(try await store.progress(for: ids[0])?.isFinished == true)
    }

    /// A playback save stamped before the import's read but committed after it still wins: the
    /// guard compares rows, not times.
    @Test func keepsASaveStampedEarlierButCommittedLater() async throws {
        let store = try makeStore()
        let ids = try await subscribe(store)
        try await store.saveProgress(Progress(episodeID: ids[0], position: 100, updatedAt: Date(timeIntervalSince1970: 0)))
        let observed = try await store.progress(for: ids[0])
        try await store.saveProgress(Progress(episodeID: ids[0], position: 900, updatedAt: Date(timeIntervalSince1970: 1)))

        let wrote = try await store.applyImportedHistory(
            .saveProgress(Progress(episodeID: ids[0], position: 120, updatedAt: Date())), expecting: observed)
        #expect(!wrote)
        #expect(try await store.progress(for: ids[0])?.position == 900)
        #expect(try await !store.applyImportedHistory(.markPlayed(ids[0]), expecting: observed))
        #expect(try await store.progress(for: ids[0])?.isFinished == false)
    }
}
