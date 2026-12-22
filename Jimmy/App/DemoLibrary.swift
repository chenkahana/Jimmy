import Foundation
import JimmyKit
#if DEBUG
import AVFoundation
import UIKit
#endif

/// Seeds a throwaway library for `-demoLibrary` screenshots: a handful of public feeds with real
/// artwork and English titles, a few queued episodes, and one episode loaded into `Playback`
/// paused partway through — so Queue, Library and Now Playing all have real content to show.
/// `seed(into:)` runs on every `-demoLibrary` launch (not just the first), since `Playback` is
/// in-memory per process even when the underlying database is reused across relaunches.
///
/// Only ever runs against `AppModel.launchDatabasePath(...)`'s demo path (a fresh temp file),
/// never the user's real `jimmy.db` — see `JimmyApp.init()`, which is the only caller.
enum DemoLibrary {
    /// The launch argument that switches `JimmyApp` onto this throwaway demo library.
    static let launchArgument = "-demoLibrary"

    static func isRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains(launchArgument)
    }

    /// A fresh, private path for the demo library, in a temp directory — never the user's real
    /// database.
    ///
    /// `JIMMY_DEMO_DB_ID` — set by `Tools/screenshots.sh` as a `SIMCTL_CHILD_` environment
    /// variable, since `xcrun simctl launch` only otherwise accepts extra argv, not env vars —
    /// keeps every relaunch in one screenshot run on the same demo database, so `seed(into:)`
    /// only has to subscribe to the demo feeds over the network once per run (see its own early
    /// return below), not once per screen captured. Any other `-demoLibrary` launch (a plain
    /// `make run`, say) falls back to a fresh id, same as before.
    static func makeDatabasePath() -> String {
        let runID = ProcessInfo.processInfo.environment["JIMMY_DEMO_DB_ID"] ?? UUID().uuidString
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppModel-Demo-\(runID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("jimmy.db").path
    }

    /// If `Tools/screenshots.sh` asked for a specific screen via `JIMMY_SCREENSHOT_ROUTE` (a
    /// `jimmy://` URL, passed the same `SIMCTL_CHILD_` way as `JIMMY_DEMO_DB_ID`), navigates there
    /// in-process through the same `DeepLinkRouter` a real `jimmy://` deep link uses. Deliberately
    /// never goes through `UIApplication.open(_:)` (what `xcrun simctl openurl` drives) — that path
    /// can trigger iOS's "Open in…" confirmation, which blocks the simulator until a human taps it
    /// away, something a screenshot script run from the command line has no way to do.
    @MainActor
    static func navigateToScreenshotRouteIfRequested() {
        guard let routeString = ProcessInfo.processInfo.environment["JIMMY_SCREENSHOT_ROUTE"],
              let routeURL = URL(string: routeString),
              let deepLink = DeepLinkRouter.shared.parse(url: routeURL) else { return }
        DeepLinkRouter.shared.navigate(to: deepLink)
    }

    /// Public feeds picked for reliable artwork and English titles — verified to parse with
    /// `FeedParser` (title, artwork and audio enclosures all present) before being added here.
    static let feedURLs: [URL] = [
        "https://feeds.npr.org/510289/podcast.xml", // Planet Money
        "https://www.thisamericanlife.org/podcast/rss.xml", // This American Life
        "https://feeds.simplecast.com/EmVW7VGp", // Radiolab
        "https://feeds.simplecast.com/BqbsxVfO", // 99% Invisible
        "https://feeds.simplecast.com/6HKOhNgS", // Hard Fork
        "https://rss.amperwave.net/v2/feed/audacynetwork/search-engine", // Search Engine
    ].compactMap(URL.init(string:))

    /// How many episodes (across distinct podcasts, for visual variety) to add to the queue.
    private static let queuedEpisodeCount = 4

    /// Where to pause the Now Playing episode, so the mini player and Now Playing screen show a
    /// mid-episode position instead of 0:00.
    private static let nowPlayingPosition: TimeInterval = 12 * 60

    /// Subscribes to `feedURLs`, queues a handful of recent episodes, and loads the first of them
    /// into `Playback`, paused at `nowPlayingPosition`. Called from `JimmyApp.init()`, guarded by
    /// `isRequested()`, on every launch — not just the first. Every store call is best-effort
    /// (`try?`): a feed that fails to fetch (no network in CI, a feed moved) just leaves the
    /// library with fewer shows rather than failing the launch.
    @MainActor
    static func seed(into model: AppModel) async {
        guard let store = model.readyStore else { return }
        #if DEBUG
        if let fixture = ProcessInfo.processInfo.environment["JIMMY_DEMO_FIXTURE"], fixture.hasPrefix("natural-queue-end") {
            do { try await seedNaturalQueueEnd(in: store, hasNoMedia: fixture.hasSuffix("-no-media"), streamed: fixture.hasSuffix("-stream")) }
            catch { assertionFailure("Natural Queue fixture could not seed: \(error)") }
            return
        }
        if let fixture = ProcessInfo.processInfo.environment["JIMMY_DEMO_FIXTURE"],
           ["playback-queue", "playback-queue-active", "playback-queue-layout"].contains(fixture) {
            do {
                let layout = fixture == "playback-queue-layout"
                let first = try await seedPlaybackQueue(in: store, playable: fixture != "playback-queue", layout: layout)
                if ProcessInfo.processInfo.environment["JIMMY_DEMO_QUEUE_PLAY_ON_LAUNCH"] == "1", let first {
                    await model.play(first)
                }
            } catch { assertionFailure("Queue fixture could not seed: \(error)") }
            return
        }
        #endif

        // A later launch against the same demo database within one screenshot run (see
        // `makeDatabasePath()`) already has the feeds subscribed and episodes queued — this skips
        // re-fetching them over the network again. `Playback` itself, below, is in-memory per
        // process though, so it still has to be set up fresh on every launch (`Tools/
        // screenshots.sh` relaunches once per screen): without that, only the very first launch
        // would ever show Now Playing with content, and every later screenshot of it would show
        // "Nothing Is Playing" despite the queue being fully seeded.
        let alreadySeededCount = (try? await store.podcasts().count) ?? 0
        let needsSeeding = alreadySeededCount < feedURLs.count

        if needsSeeding {
            for feedURL in feedURLs {
                _ = try? await model.subscribe(feedURL: feedURL)
            }
        }

        let podcasts = (try? await store.podcasts()) ?? []
        guard !podcasts.isEmpty else { return }

        var nowPlayingEpisode: JimmyKit.Episode?
        var queuedCount = 0

        for podcast in podcasts {
            guard queuedCount < queuedEpisodeCount else { break }
            let episodes = (try? await store.episodes(podcastID: podcast.id)) ?? []
            guard let episode = episodes.first(where: { $0.audioURL != nil }) else { continue }

            if needsSeeding {
                await model.ensureEpisodeIsSaved(episode)
                await model.enqueue(episode.id)
            }
            queuedCount += 1
            if nowPlayingEpisode == nil {
                nowPlayingEpisode = episode
            }
        }

        guard let nowPlayingEpisode else { return }
        await model.play(nowPlayingEpisode, startPlaying: false)
        await model.playback?.seek(to: nowPlayingPosition)
    }

    #if DEBUG
    /// Offline playback Queue UI fixture. Reusing its disposable database proves that a drop made it to disk.
    private static func seedPlaybackQueue(in store: Store, playable: Bool, layout: Bool) async throws -> JimmyKit.Episode? {
        guard try await store.podcasts().isEmpty else { return nil }
        let podcast = JimmyKit.Podcast(title: "Field Notes", cleanTitle: "Field Notes", author: "Jimmy QA",
                                       feedURL: URL(string: "https://example.invalid/fixture.xml")!)
        let audio = playable ? try makeFixtureAudio() : nil
        // Public CI uses original artwork and invented titles, not anyone's listening history.
        let titles: [String]
        if layout {
            // A local Debug-only override reproduces a reported title without adding listening data to CI.
            let localTitle = ProcessInfo.processInfo.environment["JIMMY_QA_LOCAL_QUEUE_TITLE"]
                .map { String($0.prefix(500)) }.flatMap { $0.isEmpty ? nil : $0 }
            titles = [localTitle ?? "מסע בעקבות האור הראשון | סיפורים מהדרך, פרק 108", "Hi",
                      "The very long Queue title that otherwise needs several lines in this card and still keeps everything centered"]
        } else {
            titles = playable
                ? ["מסע בעקבות האור הראשון | סיפורים מהדרך", "לילה במדבר | קולות ורגעים מתחת לכוכבים"]
                : ["The first light", "Under the canopy"]
        }
        let covers = playable ? try (0..<titles.count).map(makeFixtureCover(index:)) : []
        let episodes = titles + ["Across the ridgeline", "The river below", "A warmer current",
                                 "Distant weather", "Overnight watch", "The long way home"]
        var firstPlayable: JimmyKit.Episode?
        for (index, title) in episodes.enumerated() {
            let episode = JimmyKit.Episode(podcastID: podcast.id, title: title, audioURL: index == 0 ? audio : nil,
                                           publishedDate: playable ? .now : nil,
                                           duration: index == 0 && playable ? 300 : 1800 + TimeInterval(index) * 180,
                                           artworkURL: covers.indices.contains(index) ? covers[index] : nil,
                                           isNew: false)
            try await store.addLocalEpisode(episode, to: podcast)
            try await store.enqueue(episode.id, at: index + 1)
            if index == 0, playable {
                try await store.saveProgress(JimmyKit.Progress(episodeID: episode.id, position: 65))
                firstPlayable = episode
            }
        }
        return firstPlayable
    }

    /// Generate square geometric covers offline for the layout fixture.
    private static func makeFixtureCover(index: Int) throws -> URL {
        let size = CGSize(width: 128, height: 128)
        let art = UIGraphicsImageRenderer(size: size).image { context in
            let palette: [UIColor] = index == 0
                ? [UIColor(red: 0.98, green: 0.67, blue: 0.30, alpha: 1), UIColor(red: 0.63, green: 0.22, blue: 0.12, alpha: 1)]
                : [UIColor(red: 0.26, green: 0.71, blue: 0.69, alpha: 1), UIColor(red: 0.06, green: 0.34, blue: 0.43, alpha: 1)]
            palette[0].setFill()
            context.fill(CGRect(origin: .zero, size: size))
            palette[1].setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 15, y: 22, width: 98, height: 98))
            UIColor(white: 1, alpha: 0.86).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 47, y: 22, width: 34, height: 34))
        }
        let url = URL(fileURLWithPath: makeDatabasePath()).deletingLastPathComponent()
            .appendingPathComponent("queue-cover-\(index).png")
        guard let png = art.pngData() else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url, options: .atomic)
        return url
    }

    /// Exercise AVPlayer and the real time/progress callbacks without using another publisher's audio.
    private static func seedNaturalQueueEnd(in store: Store, hasNoMedia: Bool, streamed: Bool) async throws {
        guard try await store.podcasts().isEmpty else { return }
        let podcast = JimmyKit.Podcast(title: "Native Queue Proof", cleanTitle: "Native Queue Proof", author: "Jimmy QA",
                                       feedURL: URL(string: "https://example.invalid/queue-proof.xml")!)
        var fixtures: [(String, URL?, Double)] = [
            ("First finite episode", try naturalTone(name: "eof-first", seconds: 16, frequency: 309), 16),
            ("Second playable episode", try naturalTone(name: "eof-second", seconds: 55, frequency: 508), 55),
            ("Third playable episode", try naturalTone(name: "eof-third", seconds: 55, frequency: 625), 55),
        ]
        if streamed {
            let root = URL(string: "https://127.0.0.1:18759")!
            fixtures = [
                ("First finite episode", root.appendingPathComponent("first.m4a"), 26),
                ("Second playable episode", root.appendingPathComponent("second.m4a"), 120),
                ("Third playable episode", root.appendingPathComponent("third.m4a"), 75),
            ]
        }
        if hasNoMedia { fixtures.insert(("Feed entry without audio", nil, 12), at: 1) }
        for (index, row) in fixtures.enumerated() {
            let episode = JimmyKit.Episode(podcastID: podcast.id, title: row.0, audioURL: row.1, duration: row.2)
            try await store.addLocalEpisode(episode, to: podcast)
            try await store.enqueue(episode.id, at: index + 1)
            if streamed, index == 1 {
                try await store.saveProgress(JimmyKit.Progress(episodeID: episode.id, position: 24))
            }
        }
    }

    private static func naturalTone(name: String, seconds: Int, frequency: Double) throws -> URL {
        let url = URL(fileURLWithPath: makeDatabasePath()).deletingLastPathComponent().appendingPathComponent("\(name).caf")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = 16_000
        for i in 0..<16_000 { samples[i] = Float(0.12 * sin(Double(i) * frequency * 2 * .pi / 16_000)) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for _ in 0..<seconds { try file.write(from: buffer) }
        return url
    }

    private static func makeFixtureAudio() throws -> URL {
        let url = URL(fileURLWithPath: makeDatabasePath()).deletingLastPathComponent()
            .appendingPathComponent("queue-playback.caf")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 80_000),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = 80_000
        samples.update(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for _ in 0..<30 { try file.write(from: buffer) }
        return url
    }
    #endif
}
