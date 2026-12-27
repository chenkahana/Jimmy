import Foundation
@testable import JimmyKit

/// A made-up library of 87 shows for the speed benchmarks, the same on every run. The app's benchmarks use it too.
nonisolated struct BigLibrary: Sendable {
    static let showCount = 87

    let podcasts: [Podcast]
    /// Newest first within each show. The first two shows are long ones: 600 and 2,000 episodes.
    let episodes: [[Episode]]

    var allEpisodes: [Episode] { episodes.flatMap { $0 } }
    var count: Int { episodes.reduce(0) { $0 + $1.count } }

    /// - Parameters:
    ///   - usualCount: Episodes in each show but the first two.
    ///   - hasArtwork: Gives every episode a cover of its own, on `art.invalid`.
    init(usualCount: Int, hasArtwork: Bool = false) {
        var random = Seeded(state: 87)
        var podcasts: [Podcast] = []
        var episodes: [[Episode]] = []
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        for index in 0..<Self.showCount {
            let feedURL = Self.url("https://feeds.invalid/\(index).xml")
            let title = "\(Self.words.randomElement(using: &random) ?? "") \(Self.words.randomElement(using: &random) ?? "") \(index)"
            let id = FeedIDs.generatePodcastID(from: feedURL)
            let count = index == 0 ? 600 : index == 1 ? 2_000 : usualCount
            podcasts.append(Podcast(
                id: id, title: title, cleanTitle: title, author: "Author \(index)", description: Self.text(40, &random),
                feedURL: feedURL, artworkURL: hasArtwork ? Self.url("https://art.invalid/show-\(index).jpg") : nil,
                lastEpisodeDate: now, createdAt: now.addingTimeInterval(-90 * 86_400)
            ))
            episodes.append((0..<count).map { number in
                Episode(
                    id: UUID(uuid: random.uuid()), podcastID: id,
                    title: "\(count - number): \(Self.text(7, &random))",
                    audioURL: Self.url("https://audio.invalid/\(index)/\(number).mp3"),
                    publishedDate: now.addingTimeInterval(-Double(number) * 86_400 - Double(index) * 600),
                    duration: 3_600,
                    artworkURL: hasArtwork ? Self.url("https://art.invalid/\(index)-\(number).jpg") : nil,
                    // About 1.5 KB of HTML, as feeds have.
                    description: "<p>\(Self.text(100, &random))</p><p><a href=\"https://example.invalid\">Notes</a> &amp; \(Self.text(100, &random))</p>"
                )
            })
        }
        self.podcasts = podcasts
        self.episodes = episodes
    }

    func save(in store: Store, started: Int = 0, queued: Int = 0) async throws {
        let progress = allEpisodes.prefix(started).enumerated().map { index, episode in
            Progress(episodeID: episode.id, position: Double(60 + index % 3_000), duration: 3_600, isFinished: index % 3 == 0,
                     updatedAt: Date(timeIntervalSince1970: 1_796_000_000 + Double(index)))
        }
        let guids = Dictionary(uniqueKeysWithValues: allEpisodes.map { ($0.id, "guid-\($0.id.uuidString)") })
        try await store.restore(podcasts: podcasts, episodes: allEpisodes, progress: progress, bookmarks: [], guids: guids)
        for (index, episode) in episodes[2...].compactMap(\.first).prefix(queued).enumerated() {
            try await store.enqueue(episode.id, at: index + 1)
        }
    }

    /// The show as its publisher's feed.
    func feed(_ index: Int) -> Data {
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.timeZone = TimeZone(secondsFromGMT: 0)
        dates.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let items = episodes[index].map { episode in
            """
            <item><title>\(episode.title)</title><guid isPermaLink="false">\(episode.id.uuidString)</guid>
            <pubDate>\(dates.string(from: episode.publishedDate ?? .now))</pubDate><itunes:duration>3600</itunes:duration>
            <enclosure url="\(episode.audioURL?.absoluteString ?? "")" type="audio/mpeg" length="1"/>
            <description><![CDATA[\(episode.description ?? "")]]></description></item>
            """
        }.joined()
        return Data("""
            <?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
            <title>\(podcasts[index].title)</title><itunes:author>\(podcasts[index].author)</itunes:author>\(items)</channel></rss>
            """.utf8)
    }

    private static func url(_ text: String) -> URL { URL(string: text) ?? URL(fileURLWithPath: "/") }

    private static func text(_ count: Int, _ random: inout Seeded) -> String {
        (0..<count).map { _ in words.randomElement(using: &random) ?? "" }.joined(separator: " ")
    }

    private static let words = [
        "the", "night", "garden", "history", "science", "money", "planet", "radio", "story", "interview", "with", "people",
        "making", "music", "football", "climate", "language", "future", "city", "ocean", "letters", "from", "home", "market",
        "startup", "design", "kitchen", "election", "murder", "mystery", "daily", "weekly", "news", "how", "why", "we",
        "remember", "forget", "sleep", "learn", "שלום", "היסטוריה"
    ]
}

private nonisolated struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func uuid() -> uuid_t {
        withUnsafeBytes(of: (next(), next())) { $0.loadUnaligned(as: uuid_t.self) }
    }
}

/// Prints one line per measurement, starting with `JIMMY_BENCH`. `Tools/bench` collects them.
nonisolated enum Bench {
    static var isOn: Bool { ProcessInfo.processInfo.environment["JIMMY_BENCH"] == "1" }

    private static let start = ContinuousClock.now

    static func report(_ name: String, _ samples: [Double], unit: String = "ms", note: String = "") {
        let sorted = samples.sorted()
        guard let first = sorted.first, let last = sorted.last else { return line("\(name) | no samples | \(note)") }
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        line(String(format: "%@ | median %.2f %@ | min %.2f | max %.2f | n=%d | %@", name, median, unit, first, last, sorted.count, note))
    }

    static func line(_ text: String) {
        let text = "JIMMY_BENCH \(text) | at \(start.duration(to: .now).components.seconds) s\n"
        print(text, terminator: "")
        guard let path = ProcessInfo.processInfo.environment["JIMMY_BENCH_OUT"],
              let file = FileHandle(forWritingAtPath: path) else { return }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: Data(text.utf8))
        try? file.close()
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    static func time(
        isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Void
    ) async rethrows -> Double {
        let start = ContinuousClock.now
        try await work()
        return milliseconds(start.duration(to: .now))
    }

    /// Runs `work` once to warm up, then `runs` times for the report.
    static func measure(
        _ name: String, runs: Int = 5, note: String = "", isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> Void
    ) async rethrows {
        try await work()
        var samples: [Double] = []
        for _ in 0..<runs { samples.append(try await time(work)) }
        report(name, samples, note: note)
    }
}
