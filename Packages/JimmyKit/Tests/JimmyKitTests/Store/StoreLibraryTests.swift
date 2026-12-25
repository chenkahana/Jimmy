import Foundation
import GRDB
import Testing
@testable import JimmyKit

/// `Store`'s podcast-subscription surface (`observePodcasts`, `subscribe`, `unsubscribe`,
/// `apply`) — the Library screen's entire read/write path onto the database.
struct StoreLibraryTests {
    private func makeStore() throws -> (store: Store, path: String) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-library-\(UUID().uuidString).sqlite")
            .path
        return (try Store(path: path), path)
    }

    private func parseFixture(_ filename: String, feedURL: URL) throws -> ParsedFeed {
        let data = try FeedFixtures.data(filename)
        let podcastID = FeedIDs.generatePodcastID(from: feedURL)
        return try FeedParser.parse(data: data, podcastID: podcastID, feedURL: feedURL)
    }

    // MARK: - subscribe

    @Test func subscribeInsertsThePodcastAndItsEpisodes() async throws {
        let (store, _) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)

        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)

        #expect(podcast.title == "Libsyn Example Show")
        #expect(podcast.feedURL == feedURL)
        #expect(podcast.id == FeedIDs.generatePodcastID(from: feedURL))

        let episodes = try await store.episodes(podcastID: podcast.id)
        #expect(episodes.count == 2)
    }

    @Test func subscribeIsIdempotentOnFeedURL() async throws {
        let (store, _) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)

        let first = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        let second = try await store.subscribe(feedURL: feedURL, parsed: parsed)

        #expect(first.id == second.id)
        let allPodcasts = try await store.podcasts()
        #expect(allPodcasts.count == 1)
    }

    // MARK: - episodes

    @Test func episodesLimitReturnsOnlyTheNewestNByPublishedDate() async throws {
        let (store, _) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)

        // Three more episodes, each a day apart and all well after the fixture's (Jan 2024)
        // episodes, so "newest" has an unambiguous order.
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let extraEpisodes = (0..<3).map { offset in
            Episode(
                podcastID: podcast.id,
                title: "Extra \(offset)",
                publishedDate: baseDate.addingTimeInterval(TimeInterval(offset) * 86_400)
            )
        }
        try await store.pool.write { db in
            for episode in extraEpisodes {
                try episode.insert(db)
            }
        }

        let limited = try await store.episodes(podcastID: podcast.id, limit: 2)

        #expect(limited.count == 2)
        #expect(limited.map(\.title) == ["Extra 2", "Extra 1"])
        let unlimited = try await store.episodes(podcastID: podcast.id)
        #expect(unlimited.count == 5)
    }

    // MARK: - unsubscribe

    @Test func unsubscribeDeletesThePodcastAndCascadesToEverythingThatReferencesItsEpisodes() async throws {
        let (store, _) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        let episodeID = try await store.episodes(podcastID: podcast.id)[0].id

        try await store.enqueue(episodeID, at: 1)
        try await store.saveProgress(Progress(episodeID: episodeID, position: 12, duration: 300, isFinished: false))

        try await store.unsubscribe(podcast.id)

        let remainingPodcasts = try await store.podcasts()
        #expect(remainingPodcasts.isEmpty)
        let remainingEpisodes = try await store.episodes(podcastID: podcast.id)
        #expect(remainingEpisodes.isEmpty)
        let remainingQueue = try await store.queue()
        #expect(remainingQueue.isEmpty)
        let remainingProgress = try await store.progress(for: episodeID)
        #expect(remainingProgress == nil)
    }

    // MARK: - apply

    @Test func applyNotModifiedIsANoOp() async throws {
        let (store, _) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)

        let inserted = try await store.apply(
            FeedRefreshOutcome(podcastID: podcast.id, result: .success(.notModified))
        )

        #expect(inserted.isEmpty)
        let episodes = try await store.episodes(podcastID: podcast.id)
        #expect(episodes.count == 2)
    }

    @Test func applyUpdatedInsertsOnlyGenuinelyNewEpisodesAndLeavesExistingOnesUntouched() async throws {
        let (store, path) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        let firstEpisodeID = try await store.episodes(podcastID: podcast.id).first!.id

        // Mark the first episode as played, the way the legacy app still would, to prove a
        // refresh never touches it.
        let pool = try DatabasePool(path: path)
        try await pool.write { db in
            try db.execute(sql: "UPDATE episodes SET played = 1 WHERE id = ?", arguments: [firstEpisodeID.uuidString])
        }
        try pool.close()

        // Re-parse the same fixture (same two episodes — nothing new) plus one appended item.
        var reparsed = parsed
        let newEpisode = Episode(
            id: UUID(),
            podcastID: podcast.id,
            title: "Episode 3: Brand New",
            audioURL: URL(string: "https://example.com/libsyn/episode-003.mp3"),
            publishedDate: Date()
        )
        reparsed.episodes.append(newEpisode)

        let outcome = FeedRefreshOutcome(
            podcastID: podcast.id,
            result: .success(.updated(reparsed, etag: "\"abc123\"", lastModified: nil))
        )
        let inserted = try await store.apply(outcome)

        #expect(inserted == [newEpisode.id])

        let episodes = try await store.episodes(podcastID: podcast.id)
        #expect(episodes.count == 3)

        // The pre-existing episode's legacy `played` flag (set above, outside anything `apply`
        // writes) survived the refresh untouched.
        let pool2 = try DatabasePool(path: path)
        let stillPlayed = try await pool2.read { db in
            try Bool.fetchOne(db, sql: "SELECT played FROM episodes WHERE id = ?", arguments: [firstEpisodeID.uuidString])
        }
        try pool2.close()
        #expect(stillPlayed == true)

        let updatedPodcast = try await store.podcasts().first { $0.id == podcast.id }
        #expect(updatedPodcast?.etag == "\"abc123\"")
    }

    @Test(arguments: ["https://cdn.example.com/episode.mp3?token=renewed", "https://new-host.example.com/media.mp3",
                      "https://cdn.example.com/episode.mp3?token=old"])
    func refreshReusesPublisherGUIDWhenTheEnclosureOrTitleChanges(_ correctedURL: String) async throws {
        let (store, path) = try makeStore()
        let feedURL = URL(string: "https://publisher.example.com/feed.xml")!
        func read(_ title: String, _ audio: String) throws -> ParsedFeed {
            let rss = """
                <rss version="2.0"><channel><title>Fixture Show</title>
                <item><title>\(title)</title><guid isPermaLink="false">publisher-item-1</guid>
                <pubDate>Tue, 14 Nov 2023 22:13:20 GMT</pubDate><description>Notes for \(title)</description>
                <enclosure url="\(audio)" type="audio/mpeg" length="32000"/>
                </item></channel></rss>
                """
            return try FeedParser.parse(data: Data(rss.utf8), podcastID: FeedIDs.generatePodcastID(from: feedURL), feedURL: feedURL)
        }
        let initial = try read("Old title", "https://cdn.example.com/episode.mp3?token=old")
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: initial)
        let id = try #require(try await store.episodes(podcastID: podcast.id).first?.id)
        try await store.enqueue(id, at: 1)
        try await store.markEpisodeSeen(id, podcastID: podcast.id)
        try await store.saveProgress(Progress(episodeID: id, position: 37, duration: 600, isFinished: true))

        let refreshed = try read("Corrected title", correctedURL)
        #expect(try await store.apply(.init(podcastID: podcast.id, result: .success(.updated(refreshed, etag: nil, lastModified: nil)))).isEmpty)
        let reopened = try Store(path: path)
        let rows = try await reopened.episodes(podcastID: podcast.id)
        #expect(rows.map(\.id) == [id])
        #expect(rows.first?.title == "Corrected title")
        #expect(rows.first?.description == "Notes for Corrected title")
        #expect(rows.first?.audioURL?.absoluteString == correctedURL)
        #expect(rows.first?.isNew == false)
        #expect(try await reopened.progress(for: id)?.position == 37)
        #expect(try await reopened.progress(for: id)?.isFinished == true)
        #expect(try await reopened.queue().map(\.id) == [id])
    }

    @Test func theSamePublisherGUIDDoesNotJoinDifferentFeeds() async throws {
        let (store, _) = try makeStore()
        func feed(_ name: String, _ audio: String) -> (URL, ParsedFeed) {
            let feedURL = URL(string: "https://example.com/\(name).xml")!
            let url = URL(string: "https://example.com/\(audio).mp3")!
            let id = FeedIDs.generateEpisodeID(feedURL: feedURL, audioURL: url, title: name, publishedDate: nil)
            return (feedURL, ParsedFeed(podcast: .init(title: name), episodes: [Episode(id: id, title: name, audioURL: url)],
                                        publisherItemGUIDs: ["reused-guid"]))
        }
        let (firstURL, first) = feed("First", "one")
        let (secondURL, second) = feed("Second", "two")
        let one = try await store.subscribe(feedURL: firstURL, parsed: first)
        let two = try await store.subscribe(feedURL: secondURL, parsed: second)
        let (_, updated) = feed("Second", "three")
        #expect(try await store.apply(.init(podcastID: two.id, result: .success(.updated(updated, etag: nil, lastModified: nil)))).isEmpty)
        #expect(try await store.episodes(podcastID: one.id).map(\.id) == first.episodes.map(\.id))
        #expect(try await store.episodes(podcastID: two.id).map(\.id) == second.episodes.map(\.id))
        #expect(try await store.episodes(podcastID: two.id).first?.audioURL == updated.episodes.first?.audioURL)
    }

    @Test func applySkipsAnEpisodeAnOlderBuildSavedUnderARandomID() async throws {
        let (store, path) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
        let original = try await store.episodes(podcastID: podcast.id)

        // Give every stored episode a random id, as builds before deterministic ids did.
        let pool = try DatabasePool(path: path)
        try await pool.write { db in
            for episode in original {
                try db.execute(sql: "UPDATE episodes SET id = ? WHERE id = ?", arguments: [UUID().uuidString, episode.id.uuidString])
            }
        }
        try pool.close()

        let outcome = FeedRefreshOutcome(
            podcastID: podcast.id,
            result: .success(.updated(parsed, etag: nil, lastModified: nil))
        )
        let inserted = try await store.apply(outcome)

        #expect(inserted.isEmpty)
        #expect(try await store.episodes(podcastID: podcast.id).count == original.count)
    }

    @Test func applyFailureIsANoOp() async throws {
        let (store, _) = try makeStore()
        let feedURL = URL(string: "https://libsyn-example.libsyn.com/feed.xml")!
        let parsed = try parseFixture("04_libsyn_style_basic.xml", feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)

        let inserted = try await store.apply(
            FeedRefreshOutcome(podcastID: podcast.id, result: .failure(.fetch(underlying: "offline")))
        )

        #expect(inserted.isEmpty)
        let episodes = try await store.episodes(podcastID: podcast.id)
        #expect(episodes.count == 2)
    }

    // MARK: - observePodcasts

    @Test func observePodcastsSortsByLatestEpisodeDateThenTitle() async throws {
        let (store, _) = try makeStore()

        let olderFeedURL = URL(string: "https://example.com/older.xml")!
        var olderFeed = try parseFixture("04_libsyn_style_basic.xml", feedURL: olderFeedURL)
        olderFeed.podcast.title = "Z Show"
        for index in olderFeed.episodes.indices {
            olderFeed.episodes[index].publishedDate = Date(timeIntervalSince1970: 1_000)
        }
        _ = try await store.subscribe(feedURL: olderFeedURL, parsed: olderFeed)

        let newerFeedURL = URL(string: "https://example.com/newer.xml")!
        var newerFeed = try parseFixture("04_libsyn_style_basic.xml", feedURL: newerFeedURL)
        newerFeed.podcast.title = "A Show"
        for index in newerFeed.episodes.indices {
            newerFeed.episodes[index].publishedDate = Date(timeIntervalSince1970: 2_000)
        }
        _ = try await store.subscribe(feedURL: newerFeedURL, parsed: newerFeed)

        var iterator = store.observePodcasts().makeAsyncIterator()
        let podcasts = try await iterator.next()

        #expect(podcasts?.map(\.title) == ["A Show", "Z Show"])
    }
}
