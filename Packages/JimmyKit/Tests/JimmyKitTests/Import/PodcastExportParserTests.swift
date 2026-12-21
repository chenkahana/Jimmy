import Foundation
import Testing
@testable import JimmyKit

struct PodcastExportParserTests {
    private func fixture() -> Data {
        Data("""
        {
            "format": "podcast-export history 1",
            "shows": [
                {"id": "SHOW-A", "title": "Synapse After Dark", "feed_url": "https://feeds.example.com/synapse.xml",
                 "following": true, "episodes_played": 40, "seconds_listened": 119160},
                {"id": "SHOW-B", "title": "Heard Once", "feed_url": "https://feeds.example.com/heard.xml",
                 "following": false, "episodes_played": 1, "seconds_listened": 1800},
                {"id": "SHOW-C", "title": "Members Only", "author": "Fake Studio", "private_feed": true,
                 "following": true, "episodes_played": 3, "seconds_listened": 5400},
                {"id": "SHOW-D", "title": "Apple Only Fake", "apple_id": 1000000009, "private_feed": true,
                 "following": true, "episodes_played": 0, "seconds_listened": 0}
            ],
            "episodes": [
                {"podcast_id": "SHOW-A", "show": "Synapse After Dark", "title": "How memories stick",
                 "published": "2026-04-28T10:00:00Z", "duration_seconds": 3120, "position_seconds": 3120,
                 "progress_percent": 100, "finished": true, "play_count": 1,
                 "last_played": "2026-04-30T21:12:00Z", "saved": false},
                {"podcast_id": "SHOW-A", "show": "Synapse After Dark", "title": "Sleep and the hippocampus",
                 "published": "2026-04-21T10:00:00Z", "duration_seconds": 2880, "position_seconds": 1296,
                 "progress_percent": 45, "finished": false, "play_count": 1,
                 "last_played": "2026-04-29T22:01:00Z", "saved": true},
                {"podcast_id": "SHOW-B", "show": "Heard Once", "title": "One listen",
                 "duration_seconds": 1800, "position_seconds": 0,
                 "progress_percent": 0, "finished": true, "play_count": 1, "saved": false},
                {"podcast_id": "SHOW-Z", "title": "Ghost episode",
                 "position_seconds": 10, "progress_percent": 1, "finished": false,
                 "play_count": 1, "saved": false}
            ]
        }
        """.utf8)
    }

    @Test func recognizesTheFormatMarker() {
        #expect(PodcastExportParser.recognizes(fixture()))
        #expect(!PodcastExportParser.recognizes(Data("{\"shows\": []}".utf8)))
    }

    @Test func followedShowsBecomeFeeds() throws {
        let result = try PodcastExportParser.parse(data: fixture())
        #expect(result.feeds.map(\.feedURL.absoluteString)
            == ["https://feeds.example.com/synapse.xml", "https://podcasts.apple.com/podcast/id1000000009"])
        #expect(result.feeds.map(\.title) == ["Synapse After Dark", "Apple Only Fake"])
    }

    /// No feed and no Apple id: searched for by name, like the shortcut's name-only shows.
    @Test func followedShowWithNeitherIsSearchedByName() throws {
        let result = try PodcastExportParser.parse(data: fixture())
        #expect(result.showNames == [ImportedShowName(title: "Members Only", publisher: "Fake Studio")])
    }

    /// The exporter sorts its keys, so "format" sits between the episodes and the shows, far from
    /// either end of the file.
    @Test func recognizesTheMarkerMidFile() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: fixture()) as? [String: Any])
        let episode: [String: Any] = ["podcast_id": "SHOW-A", "title": "Filler", "position_seconds": 0,
                                      "finished": true, "saved": false]
        let show: [String: Any] = ["id": "SHOW-F", "title": "Filler Show", "following": false]
        object["episodes"] = Array(repeating: episode, count: 200)
        object["shows"] = (object["shows"] as? [Any] ?? []) + Array(repeating: show, count: 200)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])
        let marker = try #require(data.range(of: Data("podcast-export history".utf8)))
        #expect(marker.lowerBound > 4096 && data.count - marker.upperBound > 4096)
        #expect(ImportFile.kind(of: data) == .podcastExportHistory)
        #expect(try ImportFile.parse(data: data).history.count == 200)
    }

    @Test func episodesBecomeHistoryWithProgress() throws {
        let result = try PodcastExportParser.parse(data: fixture())
        #expect(result.history.count == 3)

        let finished = try #require(result.history.first { $0.title == "How memories stick" })
        #expect(finished.isPlayed)
        #expect(finished.position == 3120)
        #expect(finished.feedURL?.absoluteString == "https://feeds.example.com/synapse.xml")
        #expect(finished.updatedAt == ISO8601DateFormatter().date(from: "2026-04-30T21:12:00Z"))
        #expect(finished.publishedDate == ISO8601DateFormatter().date(from: "2026-04-28T10:00:00Z"))

        let halfway = try #require(result.history.first { $0.title == "Sleep and the hippocampus" })
        #expect(!halfway.isPlayed)
        #expect(halfway.position == 1296)
        #expect(halfway.isQueued)
    }

    @Test func dateFastPathKeepsLegacyResultsForOtherFormats() throws {
        let formats = [
            "2026-07-13T19:19:47Z", "2024-02-29T01:02:03Z", "2025-02-29T01:02:03Z",
            "2026-07-13T19:19:60Z", "1969-12-31T23:59:59Z", "1970-01-01T00:00:00Z",
            "2026-07-13T19:19:47+03:00", "2026-07-13T19:19:47.352Z", "2026-07-13t19:19:47z",
            " 2026-07-13T19:19:47Z", "2026-07-13T19:19:47Z ", "tomorrow", "", "2022-12-31",
        ]
        let legacy = ISO8601DateFormatter()
        legacy.formatOptions = [.withInternetDateTime]
        let expected = formats.map { legacy.date(from: $0) }
        let rows = formats.enumerated().map { index, text -> [String: Any] in
            ["podcast_id": "a", "title": "Episode \(index)", "published": text, "last_played": text,
             "position_seconds": 15, "finished": false, "saved": false]
        }
        let payload: [String: Any] = [
            "format": "podcast-export history 1",
            "shows": [["id": "a", "title": "Fixture show", "following": true]],
            "episodes": rows,
        ]
        let result = try ImportFile.parse(data: JSONSerialization.data(withJSONObject: payload))
        #expect(result.history.map(\.publishedDate) == expected)
        #expect(result.history.map(\.updatedAt) == expected)
    }

    @Test func episodeOfUnknownShowIsSkipped() throws {
        let result = try PodcastExportParser.parse(data: fixture())
        #expect(!result.history.contains { $0.title == "Ghost episode" })
        #expect(result.skipped.contains { $0.reason.contains("Ghost episode") })
    }

    @Test func malformedJSONThrowsMalformed() {
        #expect(throws: ImportError.malformed) {
            try PodcastExportParser.parse(data: Data("{not valid json".utf8))
        }
    }

    @Test func importFileRoutesTheHistoryFile() throws {
        #expect(ImportFile.kind(of: fixture()) == .podcastExportHistory)
        let result = try ImportFile.parse(data: fixture())
        #expect(result.feeds.count == 2)
        #expect(result.history.count == 3)
    }
}
