import Foundation
import GRDB
import Testing
@testable import JimmyKit

/// How a refresh outcome lands on stored shows: matching, validators, moves and dates.
struct StoreFeedRefreshTests {
    private static let feedURL = URL(string: "https://old.example.com/feed.xml")!
    private static let newURL = URL(string: "https://new.example.com/feed.xml")!

    private struct Item {
        var title = "One"
        var guid: String?
        var audio: String? = "https://old.example.com/1.mp3"
        var date: Date? = Date(timeIntervalSince1970: 1_700_000_000)
        var notes: String?
    }

    private func makeStore() throws -> Store { try Store(path: makePath()) }

    private func makePath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("jimmykit-refresh-\(UUID().uuidString).sqlite").path
    }

    private func parsed(_ items: [Item], at url: URL = feedURL, title: String = "Show", newFeedURL: URL? = nil) -> ParsedFeed {
        let episodes = items.map { item in
            let audio = item.audio.flatMap { URL(string: $0) }
            return Episode(
                id: FeedIDs.generateEpisodeID(feedURL: url, audioURL: audio, title: item.title, publishedDate: item.date),
                title: item.title, audioURL: audio, publishedDate: item.date, description: item.notes
            )
        }
        return ParsedFeed(podcast: .init(title: title, newFeedURL: newFeedURL), episodes: episodes, publisherItemGUIDs: items.map(\.guid))
    }

    private func updated(
        _ podcast: Podcast, _ feed: ParsedFeed, etag: String? = nil, lastModified: String? = nil,
        fingerprint: String? = nil, movedTo: URL? = nil
    ) -> FeedRefreshOutcome {
        FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(feed, etag: etag, lastModified: lastModified)),
                           fingerprint: fingerprint, movedTo: movedTo)
    }

    /// Puts a show back to how it was before publisher IDs were stored.
    private func forgetGUIDs(_ store: Store) async throws {
        try await store.pool.write { db in try db.execute(sql: "UPDATE episodes SET feedGUID = NULL") }
    }

    private func guids(_ store: Store) async throws -> [String?] {
        try await store.pool.read { db in
            try Optional<String>.fetchAll(db, sql: "SELECT feedGUID FROM episodes ORDER BY title, feedGUID")
        }
    }

    // MARK: - Matching

    @Test func anEpisodeWithoutAStoredGUIDSurvivesAChangedEnclosure() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")]))
        let id = try #require(try await store.episodes(podcastID: show.id).first?.id)
        try await store.enqueue(id, at: 1)
        try await store.saveProgress(Progress(episodeID: id, position: 50, duration: 100, isFinished: false))
        try await forgetGUIDs(store)

        let changed = parsed([Item(guid: "g1", audio: "https://cdn.example.com/1.mp3"), Item(title: "Two", guid: "g2", audio: "https://cdn.example.com/2.mp3")])
        let inserted = try await store.apply(updated(show, changed))

        #expect(inserted.count == 1)
        let episode = try #require(try await store.episode(id: id))
        #expect(episode.audioURL?.absoluteString == "https://cdn.example.com/1.mp3")
        #expect(try await guids(store) == ["g1", "g2"])
        #expect(try await store.queue().map(\.id) == [id])
        #expect(try await store.progress(for: id)?.position == 50)
    }

    @Test func anAmbiguousTitleAndDateIsNotMatched() async throws {
        let store = try makeStore()
        // Two rows share a title and date.
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([
            Item(guid: "a", audio: "https://old.example.com/a.mp3"), Item(guid: "b", audio: "https://old.example.com/b.mp3"),
        ]))
        try await forgetGUIDs(store)
        #expect(try await store.apply(updated(show, parsed([Item(guid: "c", audio: "https://old.example.com/c.mp3")]))).count == 1)

        // Two items share a title and date.
        let other = try makeStore()
        let single = try await other.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "a")]))
        try await forgetGUIDs(other)
        let two = parsed([Item(guid: "x", audio: "https://old.example.com/x.mp3"), Item(guid: "y", audio: "https://old.example.com/y.mp3")])
        #expect(try await other.apply(updated(single, two)).count == 2)
    }

    @Test func anEpisodeWithAnotherStoredGUIDIsAnotherEpisode() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "morning")]))
        let evening = parsed([Item(guid: "evening", audio: "https://old.example.com/2.mp3")])
        #expect(try await store.apply(updated(show, evening)).count == 1)
    }

    /// Some shows publish the newest episode at one fixed address and give it its own later.
    @Test func aNewItemThatTakesOverAnEnclosureIsANewEpisode() async throws {
        let store = try makeStore()
        let latest = "https://old.example.com/latest.mp3"
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1", audio: latest)]))
        let first = try #require(try await store.episodes(podcastID: show.id).first?.id)

        let day = Date(timeIntervalSince1970: 1_700_086_400)
        let next = parsed([Item(title: "Two", guid: "g2", audio: latest, date: day), Item(guid: "g1")])
        #expect(try await store.apply(updated(show, next)).count == 1)
        #expect(try await store.apply(updated(show, next)).isEmpty)

        let titles = try await store.episodes(podcastID: show.id).map(\.title)
        #expect(titles == ["Two", "One"])
        #expect(try await store.episode(id: first)?.audioURL?.absoluteString == "https://old.example.com/1.mp3")
    }

    /// One recording listed twice under two GUIDs has always been one episode here.
    @Test func aRepeatedEnclosureStaysOneEpisode() async throws {
        let store = try makeStore()
        let feed = parsed([Item(title: "Rerun", guid: "g2"), Item(guid: "g1")])
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: feed)
        #expect(try await store.apply(updated(show, feed)).isEmpty)
        #expect(try await store.episodes(podcastID: show.id).map(\.title) == ["Rerun"])
    }

    @Test func aRefreshThatBringsNothingNewWritesNoShowOrEpisode() async throws {
        let store = try makeStore()
        let feed = parsed([Item(guid: "g1", notes: "Notes"), Item(title: "Rerun", audio: "https://old.example.com/2.mp3"),
                           Item(title: "Same file", audio: "https://old.example.com/2.mp3")])
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: feed)
        let before = try await store.podcast(id: show.id)
        try await store.pool.write { db in
            try db.execute(sql: """
                CREATE TEMP TABLE writes (name TEXT);
                CREATE TEMP TRIGGER t1 AFTER UPDATE ON main.episodes BEGIN INSERT INTO writes VALUES ('episodes'); END;
                CREATE TEMP TRIGGER t2 AFTER UPDATE ON main.podcasts BEGIN INSERT INTO writes VALUES ('podcasts'); END;
                """)
        }
        try await store.apply(updated(show, feed, etag: "new", lastModified: "new", fingerprint: "new"))
        let writes = try await store.pool.write { db in try String.fetchAll(db, sql: "SELECT name FROM writes") }
        #expect(writes.isEmpty)
        #expect(try await store.podcast(id: show.id) == before)

        try await store.apply(updated(show, parsed([Item(guid: "g1", notes: "Corrected")])))
        #expect(try await store.pool.write { db in try String.fetchAll(db, sql: "SELECT name FROM writes") } == ["episodes"])
    }

    @MainActor @Test func aDownloadStaysUsableWhenTheEnclosureChanges() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")]))
        let id = try #require(try await store.episodes(podcastID: show.id).first?.id)
        try await store.saveDownload(Download(episodeID: id, relativePath: "Downloads/\(id).mp3", state: .done))
        try await store.apply(updated(show, parsed([Item(guid: "g1", audio: "https://cdn.example.com/new.m4a")])))
        #expect(try await store.episodes(podcastID: show.id).map(\.id) == [id])
        #expect(try await store.downloads().map(\.relativePath) == ["Downloads/\(id).mp3"])
    }

    // MARK: - Validators

    @Test func validatorsAreSentBackUntilTheAddressOrTheParserChanges() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")]),
                                             etag: "e1", lastModified: "m1", fingerprint: "f1")
        func request() async throws -> FeedRefreshRequest {
            try #require(try await store.feedRefreshRequests(for: [show]).first)
        }
        var sent = try await request()
        #expect([sent.etag, sent.lastModified, sent.fingerprint] == ["e1", "m1", "f1"])

        try await store.apply(FeedRefreshOutcome(podcastID: show.id, result: .success(.unchanged(etag: nil, lastModified: "m2"))))
        sent = try await request()
        #expect([sent.etag, sent.lastModified, sent.fingerprint] == [nil, "m2", "f1"])

        try await store.apply(FeedRefreshOutcome(podcastID: show.id, result: .success(.notModified)))
        #expect(try await request().lastModified == "m2")

        try await store.pool.write { db in try db.execute(sql: "UPDATE feed_validators SET parserVersion = parserVersion - 1") }
        sent = try await request()
        #expect([sent.etag, sent.lastModified, sent.fingerprint] == [nil, nil, nil])

        try await store.apply(updated(show, parsed([Item(guid: "g1")]), etag: "e3", lastModified: "m3", fingerprint: "f3"))
        #expect(try await request().etag == "e3")
        try await store.pool.write { db in try db.execute(sql: "UPDATE podcasts SET feedURL = 'https://x.example.com/'") }
        #expect(try await request().etag == nil)
    }

    @Test func aShowWithoutEpisodesIsReadInFull() async throws {
        let store = try makeStore()
        let feed = parsed([Item(guid: "g1")])
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: feed, etag: "e1", lastModified: "m1", fingerprint: "f1")
        try await store.pool.write { db in try db.execute(sql: "DELETE FROM episodes") }

        let request = try #require(try await store.feedRefreshRequests(for: [show]).first)
        #expect([request.etag, request.lastModified, request.fingerprint] == [nil, nil, nil])
        #expect(try await store.apply(updated(show, feed, etag: "e1", fingerprint: "f1")).count == 1)
        #expect(try await store.feedRefreshRequests(for: [show]).first?.fingerprint == "f1")
    }

    @Test func aSavedNewAddressIsDueOnceADay() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")], newFeedURL: Self.newURL))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func isDue(_ date: Date) async throws -> Bool? {
            try await store.feedRefreshRequests(for: [show], now: date).first?.isAnnouncedURLDue
        }
        #expect(try await isDue(now) == true)
        try await store.recordFeedDispatch([show.id], at: now)
        #expect(try await isDue(now) == false)
        #expect(try await isDue(now.addingTimeInterval(86_400)) == true)
    }

    @Test func aPartialFeedAddsEpisodesButForgetsValidatorsAndKeepsLinks() async throws {
        let store = try makeStore()
        let first = parsed([Item(guid: "g1")], newFeedURL: Self.newURL)
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: first, etag: "e1", lastModified: "m1", fingerprint: "f1")

        var partial = parsed([Item(title: "Two", guid: "g2", audio: "https://old.example.com/2.mp3")])
        partial.isPartial = true
        #expect(try await store.apply(updated(show, partial)).count == 1)

        let request = try #require(try await store.feedRefreshRequests(for: [show]).first)
        #expect([request.etag, request.lastModified, request.fingerprint] == [nil, nil, nil])
        #expect(request.announcedURL == Self.newURL)
        #expect(try await store.episodes(podcastID: show.id).count == 2)
    }

    // MARK: - Moving to a new address

    @Test func aMovedShowKeepsItsIDQueueAndProgress() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([
            Item(guid: "g1"), Item(title: "No audio", audio: nil),
        ]), etag: "e1", lastModified: "m1", fingerprint: "f1")
        let before = try await store.episodes(podcastID: show.id)
        let id = try #require(before.first { $0.audioURL != nil }?.id)
        try await store.enqueue(id, at: 1)
        try await store.saveProgress(Progress(episodeID: id, position: 50, duration: 100, isFinished: false))

        // The new host gave the items new addresses and new GUIDs.
        let moved = parsed([
            Item(guid: "n1", audio: "https://new.example.com/1.mp3"), Item(title: "No audio", audio: nil),
            Item(title: "New", guid: "n2", audio: "https://new.example.com/2.mp3", date: Date(timeIntervalSince1970: 1_700_086_400)),
        ], at: Self.newURL)
        let inserted = try await store.apply(updated(show, moved, etag: "n", fingerprint: "nf", movedTo: Self.newURL))

        #expect(inserted.count == 1)
        let stored = try #require(try await store.podcast(id: show.id))
        #expect(stored.feedURL == Self.newURL)
        #expect(Set(try await store.episodes(podcastID: show.id).map(\.id)) == Set(before.map(\.id) + inserted))
        #expect(try await store.queue().map(\.id) == [id])
        #expect(try await store.progress(for: id)?.position == 50)
        let request = try #require(try await store.feedRefreshRequests(for: [stored]).first)
        #expect(request.feedURL == Self.newURL)
        #expect([request.etag, request.lastModified, request.fingerprint] == ["n", nil, "nf"])

        // The episode is known by its new GUID from here on.
        let again = parsed([Item(guid: "n1", audio: "https://new.example.com/1.mp3?token=2")], at: Self.newURL)
        #expect(try await store.apply(updated(stored, again)).isEmpty)
    }

    @Test(arguments: [
        "https://old.example.com/feed.xml", "http://old.example.com/feed.xml/", "https://new.example.com/feed.xml", "http://new.example.com/feed.xml",
    ])
    func theOldAndNewAddressBothFindAMovedShow(_ address: String) async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")]))
        try await store.apply(updated(show, parsed([Item(guid: "g1")], at: Self.newURL), movedTo: Self.newURL))

        let url = try #require(URL(string: address))
        #expect(try await store.currentFeedURL(for: url) == Self.newURL)
        #expect(try await store.subscribe(feedURL: url, parsed: parsed([Item(guid: "g1")], at: url)).id == show.id)
        #expect(try await store.podcasts().count == 1)
        #expect(try await store.episodes(podcastID: show.id).count == 1)
    }

    /// A backup has the show's ID and new address, but not the old address.
    @Test func theOldAddressFindsAMovedShowThatWasRestored() async throws {
        let store = try makeStore()
        let moved = Podcast(id: FeedIDs.generatePodcastID(from: Self.feedURL), title: "Show", cleanTitle: "Show", author: "", feedURL: Self.newURL)
        try await store.restore(podcasts: [moved], episodes: [], progress: [], bookmarks: [])
        #expect(try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([])).id == moved.id)
        #expect(try await store.podcasts().count == 1)
    }

    @Test func aShowNeverMovesOntoAnotherShowsAddress() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")], newFeedURL: Self.newURL))
        #expect(try await store.feedRefreshRequests(for: [show]).first?.announcedURL == Self.newURL)

        let other = try await store.subscribe(feedURL: Self.newURL, parsed: parsed([Item(guid: "g1", audio: "https://new.example.com/1.mp3")], at: Self.newURL))
        #expect(try await store.feedRefreshRequests(for: [show]).first?.announcedURL == nil)
        try await store.apply(updated(show, parsed([Item(guid: "g1")]), etag: "n", fingerprint: "nf", movedTo: Self.newURL))
        #expect(try await store.podcast(id: show.id)?.feedURL == Self.feedURL)
        #expect(try await store.podcast(id: other.id)?.feedURL == Self.newURL)
        #expect(try await store.feedRefreshRequests(for: [show]).first?.fingerprint == nil)
    }

    @Test func aBackupFromAnotherDeviceMapsToTheMovedShow() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")]))
        try await store.apply(updated(show, parsed([Item(guid: "g1")], at: Self.newURL), fingerprint: "f", movedTo: Self.newURL))

        // One backup from before the move, and one from a device that followed the new address directly.
        let direct = Podcast(id: FeedIDs.generatePodcastID(from: Self.newURL), title: "Show", cleanTitle: "Show", author: "", feedURL: Self.newURL)
        let extra = Episode(podcastID: direct.id, title: "Two", audioURL: URL(string: "https://new.example.com/2.mp3"))
        try await store.restore(podcasts: [show], episodes: [], progress: [], bookmarks: [])
        try await store.restore(podcasts: [direct], episodes: [extra], progress: [], bookmarks: [])

        #expect(try await store.podcasts().map(\.id) == [show.id])
        #expect(try await store.podcast(id: show.id)?.feedURL == Self.newURL)
        let stored = try await store.podcasts()
        #expect(try await store.feedRefreshRequests(for: stored).map(\.fingerprint) == [nil])
        #expect(try await store.episodes(podcastID: show.id).count == 2)
    }

    // MARK: - Future dates

    @Test func aFarFutureDateDoesNotBecomeTheLatestEpisode() async throws {
        let store = try makeStore()
        let real = Date(timeIntervalSince1970: 1_700_000_000), far = Date(timeIntervalSince1970: 4_070_908_800)
        let feed = parsed([Item(guid: "g1", date: real), Item(title: "2099", guid: "g2", audio: "https://old.example.com/2.mp3", date: far)])
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: feed)
        #expect(show.lastEpisodeDate == real)
        try await store.apply(updated(show, parsed([Item(guid: "g1", date: real, notes: "x")], title: "Renamed")))
        #expect(try await store.podcast(id: show.id)?.lastEpisodeDate == real)
    }

    @Test func anUnchangedFeedBringsForwardAnEpisodeWhoseDateArrived() async throws {
        let store = try makeStore()
        let show = try await store.subscribe(feedURL: Self.feedURL, parsed: parsed([Item(guid: "g1")]))
        let arrived = Date(timeIntervalSince1970: 1_750_000_000)
        try await store.pool.write { db in try db.execute(sql: "UPDATE episodes SET publishedDate = ?", arguments: [arrived]) }
        try await store.apply(FeedRefreshOutcome(podcastID: show.id, result: .success(.notModified)))
        #expect(try await store.podcast(id: show.id)?.lastEpisodeDate == arrived)
    }

    // MARK: - Upgrading from 7.3.2

    @Test func aDatabaseFrom732IsUpgraded() async throws {
        let path = makePath()
        let pool = try DatabasePool(path: path)
        var migrator = DatabaseMigrator()
        LegacyMigrations.register(on: &migrator)
        Migrations.register(on: &migrator, legacy: nil)
        try migrator.migrate(pool, upTo: "v31_share_links")

        let real = Date(timeIntervalSince1970: 1_700_000_000), far = Date(timeIntervalSince1970: 4_070_908_800)
        let show = Podcast(id: FeedIDs.generatePodcastID(from: Self.feedURL), title: "Show", cleanTitle: "Show", author: "",
                           feedURL: Self.feedURL, lastEpisodeDate: far, etag: "old")
        let onlyFuture = Podcast(title: "Later", cleanTitle: "Later", author: "", feedURL: Self.newURL, lastEpisodeDate: far)
        let known = Episode(podcastID: show.id, title: "Known", audioURL: URL(string: "https://old.example.com/k.mp3"), publishedDate: real)
        let unknown = Episode(podcastID: show.id, title: "Unknown", audioURL: URL(string: "https://old.example.com/u.mp3"), publishedDate: real)
        let future = Episode(podcastID: show.id, title: "2099", audioURL: URL(string: "https://old.example.com/f.mp3"), publishedDate: far)
        try await pool.write { db in
            try show.insert(db)
            try onlyFuture.insert(db)
            for episode in [known, unknown, future] { try episode.insert(db) }
            try db.execute(sql: "INSERT INTO episode_share_links (episodeID, guid) VALUES (?, 'k')", arguments: [known.id.uuidString])
            try db.execute(sql: "INSERT INTO show_share_links (podcastID, movedFeedURL) VALUES (?, 'https://moved.example.com/feed')",
                           arguments: [show.id.uuidString])
        }
        try pool.close()

        let store = try Store(path: path)
        #expect(try await store.podcast(id: show.id)?.lastEpisodeDate == real)
        #expect(try await store.podcast(id: onlyFuture.id)?.lastEpisodeDate == nil)
        let request = try #require(try await store.feedRefreshRequests(for: [show]).first)
        #expect([request.etag, request.lastModified, request.fingerprint] == [nil, nil, nil])
        #expect(request.announcedURL?.absoluteString == "https://moved.example.com/feed")

        // The publisher changed every audio address before the first refresh after the upgrade.
        let inserted = try await store.apply(updated(show, parsed([
            Item(title: "Known, renamed", guid: "k", audio: "https://cdn.example.com/k.mp3", date: real),
            Item(title: "Unknown", guid: "u", audio: "https://cdn.example.com/u.mp3", date: real),
            Item(title: "2099", guid: "f", audio: "https://cdn.example.com/f.mp3", date: far),
        ])))
        #expect(inserted.isEmpty)
        #expect(Set(try await store.episodes(podcastID: show.id).map(\.id)) == [known.id, unknown.id, future.id])
        #expect(try await store.episode(id: known.id)?.title == "Known, renamed")
    }

    @Test func theAudioAddressLookupUsesItsIndex() async throws {
        let store = try makeStore()
        let plan = try await store.pool.read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN SELECT * FROM episodes WHERE podcastID = 'a' AND audioURL = 'b' ORDER BY id = 'c' DESC, id LIMIT 1
                """).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("episodes_podcast_audio") })
    }
}
