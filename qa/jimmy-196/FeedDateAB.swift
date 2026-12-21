import Darwin
import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct PhaseOneFeedAB {
    private struct Canonical: Encodable {
        var title: String?
        var author: String?
        var description: String?
        var artwork: URL?
        var redirect: URL?
        var episodes: [Episode]
        var transcripts: [String: Transcript]
        var chapters: [String: URL]
        var guids: [String: String]
        var orderedGuids: [String?]
    }

    private func parse(_ data: Data) throws -> ParsedFeed {
        try FeedParser.parse(data: data, podcastID: FeedFixtures.samplePodcastID, feedURL: FeedFixtures.sampleFeedURL)
    }

    private func canonical(_ output: ParsedFeed) -> Canonical {
        // fetchedAt is sampled from the clock, not derived from the document; keep all other fields.
        let episodes = output.episodes.map { item in
            var fixed = item
            fixed.fetchedAt = Date(timeIntervalSince1970: 0)
            return fixed
        }
        return Canonical(title: output.podcast.title, author: output.podcast.author, description: output.podcast.description,
                         artwork: output.podcast.artworkURL, redirect: output.podcast.newFeedURL, episodes: episodes,
                         transcripts: Dictionary(uniqueKeysWithValues: output.transcripts.map { ($0.key.uuidString, $0.value) }),
                         chapters: Dictionary(uniqueKeysWithValues: output.chaptersURLs.map { ($0.key.uuidString, $0.value) }),
                         guids: Dictionary(uniqueKeysWithValues: output.guids.map { ($0.key.uuidString, $0.value) }),
                         orderedGuids: output.publisherItemGUIDs)
    }

    private func ticks() throws -> Int64 {
        var time = timespec()
        try #require(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time) == 0)
        return Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }

    private func percentile(_ values: [Double], _ q: Double) -> Double {
        values.sorted()[max(0, Int(ceil(q * Double(values.count))) - 1)]
    }

    @Test func canonicalFixtureParityAndRSSCost() throws {
        let path = try #require(ProcessInfo.processInfo.environment["JIMMY_AB_GOLDENS"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let all = try FileManager.default.contentsOfDirectory(at: FeedFixtures.directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xml" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        try #require(all.count == 25)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for fixture in all {
            let data = try Data(contentsOf: fixture)
            let name = fixture.lastPathComponent
            let bytes: Data
            if name.hasPrefix("22_") {
                // The parser must reject the whole malformed XML, not return a partial feed.
                do { _ = try parse(data); Issue.record("Malformed fixture returned a feed") }
                catch FeedError.malformed { }
                bytes = Data("{\"error\":\"malformed\"}".utf8)
            } else {
                bytes = try encoder.encode(canonical(parse(data)))
            }
            try bytes.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic)
        }
        let fixture = try FeedFixtures.data("25_large_feed_2000_items.xml")
        for _ in 0..<4 { try #require(parse(fixture).episodes.count == 2000) }
        var cpu = [Double](), wall = [Double]()
        for _ in 0..<30 {
            let w = DispatchTime.now().uptimeNanoseconds
            let start = try ticks()
            let output = try parse(fixture)
            let end = try ticks()
            let elapsed = DispatchTime.now().uptimeNanoseconds - w
            try #require(end >= start && output.episodes.count == 2000)
            cpu.append(Double(end - start) / 1_000_000)
            wall.append(Double(elapsed) / 1_000_000)
        }
        let result: [String: Any] = ["cpu_p50_ms": percentile(cpu, 0.5), "cpu_p95_ms": percentile(cpu, 0.95),
                                     "wall_p50_ms": percentile(wall, 0.5), "wall_p95_ms": percentile(wall, 0.95),
                                     "samples": cpu.count, "episodes": 2000, "bytes": fixture.count]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        try data.write(to: folder.appendingPathComponent("timing.json"))
        print("FEED_DATE_AB " + String(decoding: data, as: UTF8.self))
    }

    @Test func sampleRSSOrHistory() throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["JIMMY_AB_PROFILE"], let marker = env["JIMMY_AB_PROFILE_PID"] else { return }
        let data: Data
        if mode == "rss" {
            data = try FeedFixtures.data("25_large_feed_2000_items.xml")
        } else {
            let episodes: [[String: Any]] = (0..<5000).map { i in
                ["podcast_id": "a", "title": "Episode \(i)", "published": "2026-10-01T02:00:00Z",
                 "position_seconds": 10, "finished": false, "saved": false]
            }
            data = try JSONSerialization.data(withJSONObject: [
                "format": "podcast-export history 1", "episodes": episodes,
                "shows": [["id": "a", "title": "Fixture", "feed_url": "https://example.invalid/feed", "following": true]],
            ])
        }
        let end = ContinuousClock.now + .seconds(11)
        try Data(String(getpid()).utf8).write(to: URL(fileURLWithPath: marker), options: .atomic)
        while ContinuousClock.now < end {
            if mode == "rss" { try #require(parse(data).episodes.count == 2000) }
            else { try #require(ImportFile.parse(data: data).history.count == 5000) }
        }
    }
}
