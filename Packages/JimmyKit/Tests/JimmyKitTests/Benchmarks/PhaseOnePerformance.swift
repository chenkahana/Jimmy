import Darwin
import Foundation
import Testing
import AudioToolbox
@testable import JimmyKit

@MainActor
struct PhaseOnePerformance {
    private func ticks() throws -> Int64 {
        var time = timespec()
        try #require(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time) == 0)
        return Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }

    private func processUsage() throws -> (Double, Int64) {
        var usage = rusage()
        try #require(getrusage(RUSAGE_SELF, &usage) == 0)
        let us = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        return (us / 1_000, Int64(usage.ru_maxrss))
    }

    private func percentile(_ values: [Double], _ q: Double) -> Double {
        let sorted = values.sorted()
        return sorted[max(0, Int(ceil(q * Double(sorted.count))) - 1)]
    }

    private func report(_ name: String, cpu: [Double], wall: [Double], fields: [String: Any]) throws {
        var record = fields
        record["name"] = name
        record["samples"] = cpu.count
        record["cpu_p50_ms"] = percentile(cpu, 0.50)
        record["cpu_p95_ms"] = percentile(cpu, 0.95)
        record["wall_p50_ms"] = percentile(wall, 0.50)
        record["wall_p95_ms"] = percentile(wall, 0.95)
        let bytes = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print("JIMMY_SWIFT_BASELINE " + String(decoding: bytes, as: UTF8.self))
    }

    private func measure(_ name: String, bytes: Int, expected: Int, _ body: () throws -> Int) throws {
        for _ in 0..<3 { try #require(body() == expected) }
        var cpu = [Double](), wall = [Double]()
        for _ in 0..<25 {
            let w = DispatchTime.now().uptimeNanoseconds
            let start = try ticks()
            let count = try body()
            let stop = try ticks()
            let elapsed = DispatchTime.now().uptimeNanoseconds - w
            try #require(count == expected && stop >= start)
            cpu.append(Double(stop - start) / 1_000_000)
            wall.append(Double(elapsed) / 1_000_000)
        }
        try report(name, cpu: cpu, wall: wall, fields: ["bytes": bytes, "items": expected, "clock": "thread-cpu"])
    }

    @Test func serialSwiftBaseline() async throws {
        let feed = try FeedFixtures.data("25_large_feed_2000_items.xml")
        try measure("rss_full_model_parse", bytes: feed.count, expected: 2000) {
            try FeedParser.parse(data: feed, podcastID: FeedFixtures.samplePodcastID, feedURL: FeedFixtures.sampleFeedURL).episodes.count
        }
        let n = 2000
        let urls = (0..<n).map { "https://example.invalid/feed/\($0).xml" }
        let outline = urls.enumerated().map { #"<outline text="Show \#($0.offset)" xmlUrl="\#($0.element)"/>"# }.joined()
        let opml = Data("<opml version=\"1.0\"><body>\(outline)</body></opml>".utf8)
        let rows = urls.enumerated().map { ["title": "Show \($0.offset)", "feedUrl": $0.element] }
        let apple = try JSONSerialization.data(withJSONObject: rows)
        let google = try JSONSerialization.data(withJSONObject: ["subscriptions": rows])
        let spotify = Data(urls.joined(separator: "\n").utf8)
        try measure("opml_import", bytes: opml.count, expected: n) { try OPMLParser.parse(data: opml).feeds.count }
        try measure("apple_bulk_json_import", bytes: apple.count, expected: n) { try AppleBulkImportParser.parse(data: apple).feeds.count }
        try measure("google_takeout_json_import", bytes: google.count, expected: n) { try GoogleTakeoutParser.parse(data: google).feeds.count }
        try measure("spotify_url_list_import", bytes: spotify.count, expected: n) { SpotifyListParser.parse(data: spotify).feeds.count }
        let historyRows: [[String: Any]] = (0..<5_000).map { i in
            ["podcast_id": "a", "title": "Episode \(i)", "published": "2026-10-01T02:00:00Z",
             "position_seconds": i % 100, "finished": i % 2 == 0, "saved": false]
        }
        let history = try JSONSerialization.data(withJSONObject: [
            "format": "podcast-export history 1", "shows": [["id": "a", "title": "Show", "following": true, "feed_url": urls[0]]],
            "episodes": historyRows,
        ])
        try measure("podcast_export_history_import", bytes: history.count, expected: 5_000) { try ImportFile.parse(data: history).history.count }
        #if canImport(MediaToolbox)
        for frames in [256, 512, 1024] {
            try tap(frames: frames, boost: .off, clarity: false, label: "meter_only")
            try tap(frames: frames, boost: .normal, clarity: false, label: "normal")
            try tap(frames: frames, boost: .high, clarity: true, label: "high_clarity_meter")
        }
        #endif
        let path = try #require(ProcessInfo.processInfo.environment["JIMMY_BENCH_PCM"])
        let url = URL(fileURLWithPath: path)
        _ = try await AudioAnalyzer.analyze(fileURL: url)
        var cpu = [Double](), wall = [Double]()
        let firstRSS = try processUsage().1
        for _ in 0..<7 {
            let w = DispatchTime.now().uptimeNanoseconds
            let start = try processUsage().0
            let analysis = try await AudioAnalyzer.analyze(fileURL: url)
            let stop = try processUsage().0
            let elapsed = DispatchTime.now().uptimeNanoseconds - w
            try #require(analysis.integratedLUFS != nil && analysis.samplePeak > 0 && stop >= start)
            cpu.append(stop - start)
            wall.append(Double(elapsed) / 1_000_000)
        }
        try report("episode_analysis_decode_loudness_silence", cpu: cpu, wall: wall, fields: [
            "input_seconds": 120, "channels": 2, "sample_rate": 48_000, "clock": "isolated-test-process-cpu-including-avfoundation",
            "process_peak_rss_after_warmup_bytes": firstRSS, "process_peak_rss_at_end_bytes": try processUsage().1,
        ])
    }

    #if canImport(MediaToolbox)
    private func tap(frames: Int, boost: VolumeBoost, clarity: Bool, label: String) throws {
        let rate = 48_000.0
        let state = LoudnessTapState(boost: boost, voiceClarity: clarity, metering: true)
        let format = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        state.prepare(sampleRate: rate, format: format)
        defer { state.unprepare() }
        let input = (0..<(frames * 2)).map { i in Float(sin(Double(i / 2) * 2 * .pi * 440 / rate)) * (i % 2 == 0 ? 0.15 : 0.10) }
        var samples = [Float](repeating: 0, count: input.count)
        var cpu = [Double](), wall = [Double]()
        try input.withUnsafeBufferPointer { source in
            try samples.withUnsafeMutableBufferPointer { destination in
                let ptr = try #require(destination.baseAddress)
                let from = try #require(source.baseAddress)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
                    mDataByteSize: UInt32(input.count * MemoryLayout<Float>.size), mData: ptr))
                for index in 0..<640 {
                    ptr.update(from: from, count: input.count)
                    let w = DispatchTime.now().uptimeNanoseconds
                    let start = try ticks()
                    state.process(&list, frameCount: frames)
                    let stop = try ticks()
                    let elapsed = DispatchTime.now().uptimeNanoseconds - w
                    try #require(stop >= start)
                    if index >= 128 {
                        cpu.append(Double(stop - start) / 1_000_000)
                        wall.append(Double(elapsed) / 1_000_000)
                    }
                }
            }
        }
        try #require(state.outputLevel > 0)
        try report("tap_\(label)_\(frames)", cpu: cpu, wall: wall, fields: [
            "frames": frames, "channels": 2, "sample_rate": rate,
            "callback_budget_ms": Double(frames) * 1000 / rate, "clock": "thread-cpu",
        ])
    }
    #endif
}
