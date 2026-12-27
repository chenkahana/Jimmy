import Accelerate
import AVFoundation
import Foundation
import GRDB
import Testing
@testable import JimmyKit

/// The numbers behind docs/performance.md that need no screen. They only run with `make bench`, which builds
/// with optimization: in a debug build the audio loops are many times slower than in the app people use.
@Suite("Speed benchmarks", .serialized, .enabled(if: Bench.isOn), .timeLimit(.minutes(1)))
struct SpeedBenchmarks {
    private func makeStore() throws -> Store {
        try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).sqlite").path)
    }

    private func first<Values: AsyncSequence>(_ values: Values) async throws -> Values.Element {
        for try await value in values { return value }
        throw CancellationError()
    }

    // MARK: - Search

    @Test(arguments: [40, 170]) func search(usualCount: Int) async throws {
        let library = BigLibrary(usualCount: usualCount)
        let store = try makeStore()
        let saving = try await Bench.time { try await library.save(in: store) }
        let size = "\(library.count) episodes"
        Bench.report("library.restore", [saving], note: size)

        // Each keystroke of two searches, a word that is nowhere, and one in Hebrew.
        for text in ["", "g", "gar", "garden mystery", "zzqx"] {
            try await Bench.measure("search.today '\(text)'", note: size) {
                _ = try await first(store.observeRecentEpisodeIDs(matching: text))
            }
        }
        let plan = try await store.pool.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + Store.recentEpisodeIDsSQL(searching: true),
                             arguments: ["a", "a", "a", 100]).map { $0["detail"] as String }
        }
        Bench.line("search.today plan | \(plan.joined(separator: " / "))")

        // What an index would do. Not the app's: only here to compare.
        let building = try await Bench.time {
            try await store.pool.write { db in
                try db.execute(sql: """
                    CREATE VIRTUAL TABLE bench_search USING fts5(title, show, author, content='', tokenize='trigram');
                    INSERT INTO bench_search(rowid, title, show, author)
                    SELECT e.rowid, e.title, p.title, p.author FROM episodes e JOIN podcasts p ON p.id = e.podcastID;
                    """)
            }
        }
        Bench.report("search.fts5 build", [building], note: size)
        for text in ["gar", "garden mystery", "zzqx"] {
            try await Bench.measure("search.fts5 '\(text)'", note: size) {
                _ = try await store.pool.read { db in
                    try String.fetchAll(db, sql: """
                        SELECT e.id FROM bench_search f JOIN episodes e ON e.rowid = f.rowid
                        WHERE bench_search MATCH ? ORDER BY e.publishedDate DESC LIMIT 100
                        """, arguments: ["\"\(text)\""])
                }
            }
        }
    }

    // MARK: - A show's page

    @Test func showPage() async throws {
        let library = BigLibrary(usualCount: 170)
        let store = try makeStore()
        try await library.save(in: store, started: 2_600, queued: 50)
        for (podcast, episodes) in zip(library.podcasts, library.episodes).prefix(2) {
            let size = "\(episodes.count) episodes"
            try await Bench.measure("showpage.read", note: size) { _ = try await first(store.observeEpisodes(podcastID: podcast.id)) }
            try await Bench.measure("showpage.read without descriptions", note: size + ", prototype") {
                _ = try await store.pool.read { db in
                    try Row.fetchAll(db, sql: """
                        SELECT e.id, e.title, e.audioURL, e.publishedDate, e.duration, e.artworkURL, e.isNew,
                               r.position, r.duration AS length, r.isFinished, q.position AS place, d.state
                        FROM episodes e LEFT JOIN progress r ON r.episodeID = e.id
                        LEFT JOIN queue q ON q.episodeID = e.id LEFT JOIN downloads d ON d.episodeID = e.id
                        WHERE e.podcastID = ? ORDER BY e.publishedDate DESC
                        """, arguments: [podcast.id.uuidString]).count
                }
            }
            // While an episode plays, its place is saved every few seconds. If it is of another show, the page gets
            // nothing, and this read is all it costs.
            try await Bench.measure("showpage.read after a saved position in another show", runs: 5, note: size) {
                _ = try await store.pool.read { db in try Store.EpisodeStates(podcastID: podcast.id, db: db) }
            }
            var iterator = store.observeEpisodes(podcastID: podcast.id).makeAsyncIterator()
            _ = try await iterator.next()
            var samples: [Double] = []
            for second in 1...5 {
                let start = ContinuousClock.now
                try await store.saveProgress(Progress(episodeID: episodes[0].id, position: Double(second * 100)))
                _ = try await iterator.next()
                samples.append(Bench.milliseconds(start.duration(to: .now)))
            }
            Bench.report("showpage.update after a saved position in this show", samples, note: size)
        }
    }

    // MARK: - iCloud sync

    @Test func sync() async throws {
        let library = BigLibrary(usualCount: 170)
        let store = try makeStore()
        try await library.save(in: store, started: 5_000, queued: 80)
        let size = "\(library.count) episodes, 5000 started"
        var time = Date(timeIntervalSince1970: 1_797_100_000)
        func now() -> Date {
            time += 10
            return time
        }

        var cloud: Data?
        let firstSync = try await Bench.time { cloud = try await store.sync(with: nil, now: now()).upload }
        Bench.report("sync.first", [firstSync], note: size)
        let data = try #require(cloud)
        Bench.report("sync.document", [Double(data.count) / 1_024], unit: "KB", note: size)
        cloud = try await store.sync(with: data, now: now()).upload ?? data

        try await Bench.measure("sync.nothing changed", note: size) { _ = try await store.sync(with: cloud, now: now()) }
        try await Bench.measure("sync.nothing changed, no new episodes", note: size) {
            _ = try await store.sync(with: cloud, hasNewEpisodes: false, now: now())
        }
        var place = 100.0
        try await Bench.measure("sync.one position changed here", note: size) {
            place += 10
            try await store.saveProgress(Progress(episodeID: library.episodes[3][0].id, position: place, updatedAt: now()))
            cloud = try await store.sync(with: cloud, now: now()).upload ?? cloud
        }
        try await Bench.measure("sync.read the document", note: size) { _ = try SyncDocument(data: data) }
        let document = try SyncDocument(data: data)
        try await Bench.measure("sync.write the document", note: size) { _ = try document.written() }
        await Bench.measure("sync.merge two documents", note: size) {
            _ = SyncDocument.merge(document, document, isFirstMeeting: false)
        }

        // Tapping Play saves the last episode's place first, which has to wait for a sync that is writing.
        try await Bench.measure("save a position", note: "no sync running") {
            try await store.saveProgress(Progress(episodeID: library.episodes[4][0].id, position: 5, updatedAt: now()))
        }
        var waits: [Double] = []
        for _ in 0..<5 {
            let (current, syncTime, saveTime) = (cloud, now(), now())
            async let running = store.sync(with: current, now: syncTime)
            try await Task.sleep(for: .milliseconds(30))
            waits.append(try await Bench.time {
                try await store.saveProgress(Progress(episodeID: library.episodes[4][0].id, position: 5, updatedAt: saveTime))
            })
            _ = try await running
        }
        Bench.report("save a position", waits, note: "30 ms into a sync, \(size)")

        // A second device that has the shows and gets everything else.
        let other = try makeStore()
        try await library.save(in: other)
        let joining = try await Bench.time { _ = try await other.sync(with: cloud, now: now()) }
        Bench.report("sync.a new device gets it all", [joining], note: size)
    }

    // MARK: - Audio

    @Test func audioAnalysis() async throws {
        let minutes = 1.0
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let sampleRate = 44_100.0
        let speech = Self.speech(seconds: 60 * minutes, sampleRate: sampleRate)
        try Self.write(speech, sampleRate: sampleRate, to: url)
        let note = "ms per minute of audio, stereo 44.1 kHz AAC"
        func report(_ name: String, _ work: () async throws -> Void) async throws {
            try await work()
            var samples: [Double] = []
            for _ in 0..<3 { samples.append(try await Bench.time(work) / minutes) }
            Bench.report(name, samples, note: note)
        }

        try await report("audio.analyze") { _ = try await AudioAnalyzer.analyze(fileURL: url) }
        try await report("audio.decode only") {
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2
            ])
            reader.add(output)
            reader.startReading()
            while output.copyNextSampleBuffer() != nil {}
        }
        try await report("audio.loudness only") {
            var meter = LoudnessMeter(sampleRate: sampleRate, channelCount: 2)
            speech.withUnsafeBufferPointer { meter.process(interleaved: $0) }
            #expect(meter.integratedLUFS != nil)
        }
        try await report("audio.silence only") {
            var silence = SilenceDetector(sampleRate: sampleRate)
            speech.withUnsafeBufferPointer { silence.process(interleaved: $0, channelCount: 2) }
            #expect(!silence.finish().isEmpty)
        }
        // The same filtering and summing in blocks, for its speed only: the coefficients are placeholders.
        try await report("audio.loudness with vDSP, prototype") { Self.filterWithVDSP(speech) }

        for (name, boost, clarity) in [("off", VolumeBoost.off, false), ("normal", .normal, false),
                                       ("high and voice clarity", .high, true)] {
            try await report("audio.while playing, boost \(name)") {
                Self.play(speech, sampleRate: sampleRate, boost: boost, voiceClarity: clarity)
            }
        }
    }

    /// Noise that rises and falls like syllables, with a one-second pause every ten seconds. Interleaved stereo.
    private static func speech(seconds: Double, sampleRate: Double) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var samples = [Float](repeating: 0, count: frames * 2)
        var state: UInt32 = 1
        for frame in 0..<frames {
            let time = Double(frame) / sampleRate
            guard time.truncatingRemainder(dividingBy: 10) < 9 else { continue }
            state = state &* 1_664_525 &+ 1_013_904_223
            let noise = Float(state >> 8) / Float(1 << 23) - 1
            let level = Float(0.05 + 0.15 * abs(sin(time * 12)))
            samples[frame * 2] = noise * level
            samples[frame * 2 + 1] = noise * level * 0.8
        }
        return samples
    }

    private static func write(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000
        ])
        let chunk = 65_536
        for start in stride(from: 0, to: samples.count / 2, by: chunk) {
            let count = min(chunk, samples.count / 2 - start)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let channels = try #require(buffer.floatChannelData)
            for frame in 0..<count {
                channels[0][frame] = samples[(start + frame) * 2]
                channels[1][frame] = samples[(start + frame) * 2 + 1]
            }
            try file.write(from: buffer)
        }
    }

    private static func filterWithVDSP(_ samples: [Float]) {
        let block = 4_410
        let section = [1.5, -2.6, 1.2, -1.69, 0.73]
        var filters = (0..<2).compactMap { _ in
            vDSP.Biquad(coefficients: section + section, channelCount: 1, sectionCount: 2, ofType: Double.self)
        }
        var input = [Float](repeating: 0, count: block)
        var wide = [Double](repeating: 0, count: block)
        var total = 0.0
        samples.withUnsafeBufferPointer { all in
            guard let base = all.baseAddress else { return }
            for start in stride(from: 0, to: all.count / 2 - block, by: block) {
                for channel in 0..<2 {
                    var zero: Float = 0
                    vDSP_vsadd(base + start * 2 + channel, 2, &zero, &input, 1, vDSP_Length(block))
                    vDSP.convertElements(of: input, to: &wide)
                    let filtered = filters[channel].apply(input: wide)
                    total += vDSP.sumOfSquares(filtered) + Double(vDSP.maximumMagnitude(input))
                }
            }
        }
        #expect(total != 0)
    }

    /// Runs the code the audio thread runs, in buffers the size AVPlayer uses.
    private static func play(_ samples: [Float], sampleRate: Double, boost: VolumeBoost, voiceClarity: Bool) {
        let state = LoudnessTapState(boost: boost, voiceClarity: voiceClarity, metering: true)
        state.prepare(sampleRate: sampleRate, format: AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1,
            mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        ))
        var samples = samples
        samples.withUnsafeMutableBufferPointer { all in
            guard let base = all.baseAddress else { return }
            for start in stride(from: 0, to: all.count / 2 - 1_024, by: 1_024) {
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: 8_192, mData: UnsafeMutableRawPointer(base + start * 2)
                ))
                state.process(&list, frameCount: 1_024)
            }
        }
    }
}
