import Foundation
import GRDB
import Testing
@testable import JimmyKit

struct StoreShareLinksTests {
    private let feedURL = URL(string: "https://example.test/show/feed.xml")!

    private func parse(channel: String = "", _ items: String...) throws -> ParsedFeed {
        let xml = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:atom="http://www.w3.org/2005/Atom">
        <channel><title>Example</title>\(channel)\(items.map { "<item>\($0)</item>" }.joined())</channel></rss>
        """
        return try FeedParser.parse(data: Data(xml.utf8), podcastID: FeedIDs.generatePodcastID(from: feedURL), feedURL: feedURL)
    }

    private func item(_ name: String, _ extra: String) -> String {
        "<title>\(name)</title><enclosure url=\"https://cdn.example.test/\(name).mp3\" type=\"audio/mpeg\"/>\(extra)"
    }

    private func withStore(_ body: (Store, String) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("db.sqlite").path
        try await body(try Store(path: path), path)
    }

    // MARK: - Parsing

    @Test func readsTheShowSiteAndEachEpisodesOwnPage() throws {
        let parsed = try parse(
            channel: "<atom:link href=\"https://example.test/feed\" rel=\"self\"/><link>https://example.test/</link><itunes:block>Yes</itunes:block>",
            item("one", "<guid isPermaLink=\"false\">https://example.test/not-a-page</guid><link>https://example.test/one</link>"),
            item("two", "<guid isPermaLink=\"true\">https://example.test/two</guid>"),
            item("three", "<guid>https://example.test/three</guid>"),
            item("four", "<link>https://cdn.example.test/four.mp3</link>")
        )
        #expect(parsed.podcast.siteURL?.absoluteString == "https://example.test/")
        #expect(parsed.podcast.isUnlisted)
        let links = parsed.episodes.map { parsed.links[$0.id] }
        #expect(links.map { $0?.pageURL?.absoluteString } == ["https://example.test/one", "https://example.test/two", nil, nil])
        #expect(links[2]?.guid == "https://example.test/three")
    }

    @Test func aPageSeveralEpisodesPointAtBelongsToNone() throws {
        let parsed = try parse(item("one", "<link>https://example.test/show</link>"), item("two", "<link>https://example.test/show</link>"))
        #expect(parsed.episodes.allSatisfy { parsed.links[$0.id]?.pageURL == nil })
    }

    @Test func readsAtomAlternateLinks() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Atom</title><link href="https://example.test/atom"/>
        <entry><title>One</title><id>urn:1</id><link rel="alternate" href="https://example.test/atom/1"/>
        <link rel="enclosure" href="https://cdn.example.test/1.mp3"/></entry></feed>
        """
        let parsed = try FeedParser.parse(data: Data(xml.utf8), podcastID: UUID(), feedURL: feedURL)
        #expect(parsed.podcast.siteURL?.absoluteString == "https://example.test/atom")
        #expect(parsed.links[try #require(parsed.episodes.first?.id)]?.pageURL?.absoluteString == "https://example.test/atom/1")
    }

    // MARK: - Storage

    @Test func aRefreshUpdatesFeedLinksAndKeepsVerifiedOnes() async throws {
        try await withStore { store, path in
            let first = try parse(channel: "<link>https://example.test/</link>", item("one", "<guid>a</guid><link>https://example.test/one</link>"))
            let podcast = try await store.subscribe(feedURL: feedURL, parsed: first)
            let id = try #require(first.episodes.first?.id)
            let apple = URL(string: "https://podcasts.apple.com/us/podcast/x/id7?i=71")!
            let spotify = URL(string: "https://open.spotify.com/episode/2MAi0BvDc6GTFvKFPXnkCL")!
            try await store.saveAppleID(7, podcastID: podcast.id)
            try await store.saveAppleURL(apple, episodeID: id)
            #expect(try await store.saveSpotifyURL(spotify, episodeID: id))

            let second = try parse(item("one", "<guid>a</guid><link>https://example.test/moved</link>"))
            _ = try await store.apply(FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(second, etag: nil, lastModified: nil))))

            let reopened = try Store(path: path)
            #expect(try await reopened.shareLinks(episodeID: id)
                == EpisodeShareLinks(guid: "a", pageURL: URL(string: "https://example.test/moved"), appleURL: apple, spotifyURL: spotify))
            #expect(try await reopened.shareLinks(podcastID: podcast.id) == ShowShareLinks(appleID: 7))
            // Checked again after a while, in case the listing is gone.
            let later = Date().addingTimeInterval(Store.appleLinkLifetime + 60)
            #expect(try await reopened.shareLinks(podcastID: podcast.id, now: later)?.appleID == nil)
            #expect(try await reopened.shareLinks(episodeID: id, now: later)?.appleURL == nil)

            let replaced = try parse(item("one", "<guid>b</guid>"))
            _ = try await store.apply(FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(replaced, etag: nil, lastModified: nil))))
            let afterReplacement = try await store.shareLinks(episodeID: id)
            #expect(afterReplacement?.appleURL == nil)
            #expect(afterReplacement?.guid == "a")
            #expect(afterReplacement?.spotifyURL == spotify)
            #expect(try await store.episode(id: id)?.audioURL == first.episodes.first?.audioURL)
        }
    }

    @Test func onlyASpotifyLinkOfTheRightKindIsSaved() async throws {
        try await withStore { store, _ in
            let parsed = try parse(item("one", ""))
            let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
            let show = URL(string: "https://open.spotify.com/show/2MAi0BvDc6GTFvKFPXnkCL")!
            #expect(try await store.saveSpotifyURL(show, podcastID: podcast.id))
            #expect(!(try await store.saveSpotifyURL(show, episodeID: try #require(parsed.episodes.first?.id))))
            #expect(!(try await store.saveSpotifyURL(show, podcastID: UUID())))
        }
    }

    @Test func addsLinksToALibraryFromBeforeTheyWereStored() async throws {
        try await withStore { store, path in
            let parsed = try parse(channel: "<link>https://example.test/</link>", item("one", "<guid>a</guid>"), item("old", ""))
            let podcast = try await store.subscribe(feedURL: feedURL, parsed: parsed)
            let ids = parsed.episodes.map(\.id)
            try await store.saveProgress(Progress(episodeID: ids[0], position: 51, isFinished: false))
            try await store.pool.write { db in
                try db.execute(sql: """
                    DROP TABLE show_share_links; DROP TABLE episode_share_links;
                    DELETE FROM grdb_migrations WHERE identifier = 'v31_share_links';
                    """)
            }

            let upgraded = try Store(path: path)
            #expect(try await upgraded.shareLinks(podcastID: podcast.id) == nil)
            #expect(try await upgraded.progress(for: ids[0])?.position == 51)

            let current = try parse(channel: "<link>https://example.test/</link>", item("one", "<guid>a</guid>"))
            try await upgraded.saveShareLinks(from: current, podcastID: podcast.id, requestedEpisodeID: ids[1])
            #expect(try await upgraded.shareLinks(podcastID: podcast.id)?.siteURL != nil)
            #expect(try await upgraded.shareLinks(episodeID: ids[0])?.guid == "a")
            // Gone from the feed: known to have no links, so the feed isn't fetched for it again.
            #expect(try await upgraded.shareLinks(episodeID: ids[1]) == EpisodeShareLinks())
        }
    }
}
