import Darwin
import Foundation
import Testing
@testable import JimmyKit

@MainActor
struct HistoryDateAB {
    @Test func compareImportResultsAndTiming() throws {
        let output = try #require(ProcessInfo.processInfo.environment["JIMMY_HISTORY_AB"])
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let variants = ["2026-07-13T19:19:47Z", "2024-02-29T01:02:03Z", "2025-02-29T01:02:03Z",
                        "2026-07-13T19:19:60Z", "1969-12-31T23:59:59Z", "1970-01-01T00:00:00Z",
                        "2026-07-13T19:19:47+03:00", "2026-07-13T19:19:47.352Z", "2026-07-13t19:19:47z",
                        " 2026-07-13T19:19:47Z", "2026-07-13T19:19:47Z ", "tomorrow", "", "2022-12-31"]
        func document(rows: Int, mixed: Bool) throws -> Data {
            let episodes: [[String: Any]] = (0..<rows).map { i in
                let base = Date(timeIntervalSince1970: 1_680_000_000 + TimeInterval(i * 3607))
                let finished = i % 5 == 0
                let expectedPublished = iso.string(from: base)
                let expectedUpdated = iso.string(from: base.addingTimeInterval(Double(i + 30 * 86400)))
                return ["podcast_id": i % 104 == 0 ? "missing" : (i % 12 == 0 ? "name-only" : "A"),
                        "title": "Episode \(i)", "published": mixed && i % 3 != 0 ? variants[i % variants.count] : expectedPublished,
                        "last_played": mixed && i % 7 == 0 ? variants[(i + 3) % variants.count] : expectedUpdated,
                        "position_seconds": i % 1500, "finished": finished, "saved": i % 8 == 0]
            }
            let payload: [String: Any] = ["format": "podcast-export history 1", "episodes": episodes,
                "shows": [["id":"A","title":"Show","feed_url":"https://feeds.example.test/rss.xml","following":true],
                          ["id":"name-only","title":"Different show","following":true]]]
            return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        }
        var summary: [[String: Any]] = []
        for (label, useMixed) in [("exporter_utc_distinct", false), ("mixed_time_formats", true)] {
            let data = try document(rows: 5000, mixed: useMixed)
            let expected = try ImportFile.parse(data: data)
            let proposed = try CandidatePodcastExportParser.parse(data: data)
            try #require(expected == proposed)
            try #require(!expected.showNames.isEmpty && !expected.skipped.isEmpty && expected.history.count > 4_900)
            var baseline: [Double] = []; var candidate: [Double] = []
            for i in 0..<14 {
                for fast in (i.isMultiple(of: 2) ? [false, true] : [true, false]) {
                    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    let result = try fast ? CandidatePodcastExportParser.parse(data: data) : PodcastExportParser.parse(data: data)
                    let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
                    try #require(result == expected)
                    if i > 1 { if fast { candidate.append(cpu) } else { baseline.append(cpu) } }
                }
            }
            summary.append(["fixture":label,"rows":5000,"bytes":data.count,"full_result_parity":true,
                            "baseline_cpu_ms":baseline,"candidate_cpu_ms":candidate])
        }
        try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output))
    }
}
