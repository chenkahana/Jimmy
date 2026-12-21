import Foundation
import Testing
@testable import JimmyKit

struct StoreFeedExtrasTests {
    private let feedURL = URL(string: "https://example.test/show/feed.xml")!

    private func parse(transcript: String? = nil, chapters: String? = nil) throws -> ParsedFeed {
        let transcriptTag = transcript.map { "<podcast:transcript url=\"\($0)\" type=\"text/vtt\"/>" } ?? ""
        let chaptersTag = chapters.map { "<podcast:chapters url=\"\($0)\" type=\"application/json+chapters\"/>" } ?? ""
        let xml = """
        <rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0">
        <channel><title>Example</title><item><title>Fixture Episode</title><guid>episode-1</guid>
        <enclosure url="https://example.test/one.mp3" length="123" type="audio/mpeg"/>
        \(transcriptTag)\(chaptersTag)</item></channel></rss>
        """
        return try FeedParser.parse(data: Data(xml.utf8), podcastID: FeedIDs.generatePodcastID(from: feedURL), feedURL: feedURL)
    }

    @Test func followsAndRefreshesWithCachedExtrasWithoutResettingProgress() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("db.sqlite").path
        let store = try Store(path: path)
        let initial = try parse(transcript: "one.vtt")
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: initial, etag: "v1")
        let id = try #require(initial.episodes.first?.id)
        let original = try #require(try await store.feedExtras(for: id)?.transcript)
        #expect(original.url.absoluteString == "https://example.test/show/one.vtt")
        #expect(original.segments == nil)
        try await store.saveProgress(Progress(episodeID: id, position: 51, isFinished: false))
        let loader = FeedExtrasLoader { url in
            if url.pathExtension == "vtt" {
                return Data("WEBVTT\n\n00:00:05.000 --> 00:00:10.000\nHello from the feed\n".utf8)
            }
            return Data(#"{"version":"1.2.0","chapters":[{"startTime":0,"title":"Opening"},{"startTime":60,"title":"Main story"}]}"#.utf8)
        }
        let transcript = try await loader.transcript(original)
        #expect(try await store.cacheFeedTranscript(transcript))

        let updated = try parse(transcript: "one.vtt", chapters: "one-chapters.json")
        let changed = try await store.apply(FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(updated, etag: "v2", lastModified: nil))))
        #expect(changed.isEmpty)
        let extras = try #require(try await store.feedExtras(for: id))
        #expect(extras.transcript?.segments?.map(\.text) == ["Hello from the feed"])
        let url = try #require(extras.chaptersURL)
        let chapters = try await loader.chapters(from: url)
        #expect(try await store.cacheFeedChapters(chapters, for: id, from: url))
        let reopened = try Store(path: path)
        #expect(try await reopened.feedExtras(for: id)?.chapters?.map(\.title) == ["Opening", "Main story"])
        #expect(try await reopened.progress(for: id)?.position == 51)

        let replacement = try parse(transcript: "two.vtt")
        _ = try await store.apply(FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(replacement, etag: "v3", lastModified: nil))))
        #expect(try await store.feedExtras(for: id)?.transcript?.segments == nil)
        #expect(try await store.feedExtras(for: id)?.chapters == chapters)
        #expect(!(try await store.cacheFeedTranscript(transcript)))
    }

    @Test func parsesTimedSRTVTTAndJSONWithoutDependingOnTheNetwork() async throws {
        let base = URL(string: "https://example.test")!
        let srt = FeedExtrasLoader { _ in Data("1\r\n00:02:03,500 --> 00:02:05,000\r\nA line\r\ncontinued.\r\n".utf8) }
        let vtt = FeedExtrasLoader { _ in Data("WEBVTT\n\nNOTE skip this\n\nhello-1\n00:02.000 --> 00:08.000 align:start\n<v Pat>Talk.</v>\n".utf8) }
        let json = FeedExtrasLoader { _ in Data(#"{"segments":[{"startTime":4,"endTime":8,"body":"Later","speaker":"Pat"},{"startTime":0,"endTime":4,"body":"First"}]}"#.utf8) }
        let id = UUID()
        let srtSegments = try await srt.transcript(Transcript(episodeID: id, url: base, format: .srt)).segments
        #expect(srtSegments == [TranscriptSegment(startTime: 123.5, endTime: 125, text: "A line\ncontinued.")])
        let vttSegments = try await vtt.transcript(Transcript(episodeID: id, url: base, format: .vtt)).segments
        #expect(vttSegments == [TranscriptSegment(startTime: 2, endTime: 8, text: "Talk.", speaker: "Pat")])
        let jsonSegments = try await json.transcript(Transcript(episodeID: id, url: base, format: .json)).segments
        #expect(jsonSegments?.map(\.text) == ["First", "Later"])
    }
}
