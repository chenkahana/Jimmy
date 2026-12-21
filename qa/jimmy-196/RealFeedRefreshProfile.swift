import Darwin
import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct RealFeedRefreshProfile {
    struct Input: Sendable {
        let name: String
        let url: URL
        let bytes: Data
    }

    private func inputs() throws -> [Input] {
        let path = try #require(ProcessInfo.processInfo.environment["JIMMY_REAL_FEEDS"])
        let directory = URL(fileURLWithPath: path)
        return try String(contentsOf: directory.appendingPathComponent("feed-index.tsv"), encoding: .utf8)
            .split(separator: "\n")
            .map { row in
                let parts = row.split(separator: "\t")
                try #require(parts.count == 2)
                let url = try #require(URL(string: String(parts[1])))
                return Input(name: String(parts[0]), url: url, bytes: try Data(contentsOf: directory.appendingPathComponent(String(parts[0]) + ".xml")))
            }
    }

    @Test func profilePublicFeedCPUAndStore() async throws {
        let env = ProcessInfo.processInfo.environment
        let captured = try inputs()
        let root = URL(fileURLWithPath: try #require(env["JIMMY_REAL_FEEDS"]))
        var fixtures: [Input] = []
        var rejected: [[String: String]] = []
        // Keep a record for every public response. A malformed publisher document must not
        // masquerade as a slow parse or prevent the valid responses from being measured.
        for fixture in captured {
            do {
                let parsed = try FeedParser.parse(data: fixture.bytes, podcastID: FeedIDs.generatePodcastID(from: fixture.url), feedURL: fixture.url)
                guard !parsed.episodes.isEmpty else {
                    rejected.append(["feed": fixture.name, "reason": "No episodes"])
                    continue
                }
                fixtures.append(fixture)
            } catch {
                rejected.append(["feed": fixture.name, "reason": String(describing: error)])
            }
        }
        try JSONSerialization.data(withJSONObject: rejected, options: [.sortedKeys, .prettyPrinted])
            .write(to: root.appendingPathComponent("rejected-feeds.json"))
        print("JIMMY_PUBLIC_RSS accepted=\(fixtures.map(\.name)) rejected=\(rejected)")
        try #require(fixtures.count >= 4)
        if let marker = env["JIMMY_REAL_PROFILE_PID"] {
            let end = ContinuousClock.now + .seconds(12)
            try Data(String(getpid()).utf8).write(to: URL(fileURLWithPath: marker), options: .atomic)
            while ContinuousClock.now < end {
                for fixture in fixtures {
                    let output = try FeedParser.parse(data: fixture.bytes, podcastID: FeedIDs.generatePodcastID(from: fixture.url), feedURL: fixture.url)
                    try #require(!output.episodes.isEmpty)
                }
            }
            return
        }
        let store = try Store(path: root.appendingPathComponent("scratch.db").path)
        var metrics: [[String: Any]] = []
        for fixture in fixtures {
            let podcastID = FeedIDs.generatePodcastID(from: fixture.url)
            let parsed = try FeedParser.parse(data: fixture.bytes, podcastID: podcastID, feedURL: fixture.url)
            try #require(!parsed.episodes.isEmpty)
            let podcast = try await store.subscribe(feedURL: fixture.url, parsed: parsed, etag: "fixture")
            var parserCPU: [Double] = []; var parserWall: [Double] = []
            var applyCPU: [Double] = []; var applyWall: [Double] = []
            for _ in 0..<9 {
                let parserW = DispatchTime.now().uptimeNanoseconds
                let parserC = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let parsed = try FeedParser.parse(data: fixture.bytes, podcastID: podcastID, feedURL: fixture.url)
                parserCPU.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - parserC) / 1e6)
                parserWall.append(Double(DispatchTime.now().uptimeNanoseconds - parserW) / 1e6)
                let storeW = DispatchTime.now().uptimeNanoseconds
                let storeC = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                let inserted = try await store.apply(FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(parsed, etag: "fixture", lastModified: nil))))
                applyCPU.append(Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - storeC) / 1e6)
                applyWall.append(Double(DispatchTime.now().uptimeNanoseconds - storeW) / 1e6)
                try #require(inserted.isEmpty)
            }
            metrics.append(["feed":fixture.name,"episodes":parsed.episodes.count,"bytes":fixture.bytes.count,
                            "parse_caller_cpu_ms":parserCPU,"parse_wall_ms":parserWall,
                            "store_apply_process_cpu_ms":applyCPU,"store_apply_wall_ms":applyWall])
        }
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: root.appendingPathComponent("measurements.json"))
    }
}
