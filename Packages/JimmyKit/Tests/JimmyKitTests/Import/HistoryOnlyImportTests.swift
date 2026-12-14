import Foundation
import Testing
@testable import JimmyKit

struct HistoryOnlyImportTests {
    private let feedURL = URL(string: "https://feeds.example.com/synapse.xml")!

    private func podcast(_ title: String, feed: String) -> Podcast {
        Podcast(title: title, cleanTitle: title, author: "", feedURL: URL(string: feed)!)
    }

    private func feed() throws -> ParsedFeed {
        let rss = """
        <?xml version="1.0"?>
        <rss version="2.0"><channel><title>Synapse After Dark</title>
          <item><title>Sleep and the hippocampus</title><guid isPermaLink="false">synapse-0042</guid>
            <pubDate>Tue, 21 Apr 2026 10:00:00 GMT</pubDate><itunes:duration>2880</itunes:duration>
            <enclosure url="https://dts.podtrac.com/redirect.mp3/cdn.example.com/s42.mp3" type="audio/mpeg"/></item>
          <item><title>How memories stick</title><guid><![CDATA[ synapse-0041 ]]></guid>
            <pubDate>Tue, 14 Apr 2026 10:00:00 GMT</pubDate>
            <enclosure url="https://cdn.example.com/s41.mp3" type="audio/mpeg"/></item>
          <item><title>No guid here</title>
            <enclosure url="https://cdn.example.com/s40.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """
        return try FeedParser.parse(data: Data(rss.utf8), podcastID: UUID(), feedURL: feedURL)
    }

    @Test func feedParserKeepsEachItemsGUID() throws {
        let parsed = try feed()
        #expect(parsed.episodes.map { parsed.guids[$0.id] } == ["synapse-0042", "synapse-0041", nil])
    }

    /// Feed URL plus GUID finds the stored episode, even when the stored enclosure has no tracking prefix.
    @Test func guidMatchesTheStoredEpisode() throws {
        let stored = [
            Episode(title: "Sleep and the hippocampus", audioURL: URL(string: "https://cdn.example.com/s42.mp3"), duration: 2880),
            Episode(title: "How memories stick", audioURL: URL(string: "https://cdn.example.com/s41.mp3"), duration: 3120),
        ]
        let history = [
            ImportedEpisodeState(feedURL: feedURL, title: "", guid: "synapse-0042", position: 1296, isPlayed: false),
            ImportedEpisodeState(feedURL: feedURL, title: "", guid: "synapse-0041", isPlayed: true),
            ImportedEpisodeState(feedURL: feedURL, title: "", guid: "gone-from-feed", isPlayed: true),
        ]
        let resolved = HistoryOnlyImport.resolvingGUIDs(history, in: try feed())
        let plan = HistoryPlan.make(states: resolved, episodes: stored)

        #expect(plan.matchedCount == 2)
        #expect(plan.unmatchedCount == 1)
        #expect(plan.playedCount == 1)
        #expect(plan.inProgressCount == 1)
        #expect(plan.actions.contains(.markPlayed(stored[1].id)))
        #expect(plan.actions.contains { action in
            if case .saveProgress(let progress) = action { return progress.episodeID == stored[0].id && progress.position == 1296 }
            return false
        })
    }

    /// `download.php?id=1` and `?id=2` share a key once the query is dropped, and the episodes share a
    /// title a day apart: the GUID's exact enclosure picks the right one.
    @Test func exactEnclosureWinsOverTitleAndDate() {
        let day = Date(timeIntervalSince1970: 1_776_765_600)
        let stored = [
            Episode(title: "Weekly", audioURL: URL(string: "https://a.example.com/download.php?id=2"),
                    publishedDate: day.addingTimeInterval(86_400)),
            Episode(title: "Weekly", audioURL: URL(string: "https://a.example.com/download.php?id=1"), publishedDate: day),
        ]
        let state = ImportedEpisodeState(title: "Weekly", enclosureURL: URL(string: "https://a.example.com/download.php?id=1"),
                                         publishedDate: day, isPlayed: true)
        #expect(EpisodeMatcher.match(state, in: stored)?.id == stored[1].id)
    }

    /// Without a GUID (Podcast Export's file), the title and date find the episode.
    @Test func titleAndDateMatchWithoutAGUID() throws {
        let published = Date(timeIntervalSince1970: 1_776_765_600)
        let stored = [Episode(title: "Sleep and the Hippocampus", publishedDate: published)]
        let state = ImportedEpisodeState(podcastTitle: "Synapse After Dark", title: "Sleep and the hippocampus",
                                         publishedDate: published.addingTimeInterval(3600), isPlayed: true)
        let plan = HistoryPlan.make(states: HistoryOnlyImport.resolvingGUIDs([state], in: try feed()), episodes: stored)
        #expect(plan.actions == [.markPlayed(stored[0].id)])
    }

    /// Only followed shows get history, matched across http/https and www; nothing is followed.
    @Test func groupsByFollowedShowOnly() {
        let synapse = podcast("Synapse After Dark", feed: "https://feeds.example.com/synapse.xml")
        let daily = podcast("The Daily", feed: "https://www.example.org/daily/rss/")
        let history = [
            ImportedEpisodeState(feedURL: URL(string: "http://feeds.example.com/synapse.xml"), title: "", guid: "a", isPlayed: true),
            ImportedEpisodeState(feedURL: URL(string: "http://example.org/daily/rss"), title: "", guid: "b", isPlayed: true),
            ImportedEpisodeState(podcastTitle: "the daily", title: "Monday", isPlayed: true),
            ImportedEpisodeState(feedURL: URL(string: "https://feeds.example.com/unfollowed.xml"), title: "", guid: "c", isPlayed: true),
        ]
        let grouped = HistoryOnlyImport.group(history, podcasts: [synapse, daily])
        #expect(grouped.byPodcast[synapse.id]?.map(\.guid) == ["a"])
        #expect(grouped.byPodcast[daily.id]?.count == 2)
        #expect(grouped.notFollowed == 1)
    }

    @Test func readsBothHistoryFiles() throws {
        let csv = Data("Feed URL,Episode ID,Playback position,Has been played?\nhttps://a.example.com/rss,g,,Yes\n".utf8)
        #expect(try HistoryOnlyImport.history(from: csv).map(\.guid) == ["g"])

        let json = Data("""
        {"format": "podcast-export history 1",
         "shows": [{"id": "S", "title": "Show", "feed_url": "https://a.example.com/rss", "following": true}],
         "episodes": [{"podcast_id": "S", "title": "E", "position_seconds": 0, "finished": true, "saved": false}]}
        """.utf8)
        #expect(try HistoryOnlyImport.history(from: json).map(\.title) == ["E"])

        #expect(throws: ImportError.malformed) {
            try HistoryOnlyImport.history(from: Data("<opml></opml>".utf8))
        }
    }
}
