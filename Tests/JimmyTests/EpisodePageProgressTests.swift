import AVFoundation
import GRDB
@testable import JimmyKit
import SwiftUI
import Vision
import XCTest
@testable import Jimmy

/// An episode's page follows the player while it holds that episode, and shows the saved state otherwise.
@MainActor
final class EpisodePageProgressTests: XCTestCase {
    private let saved = EpisodePageProgress(position: 600, duration: 3_600, isFinished: false)
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        AppModel.current = nil
        try await super.tearDown()
    }

    /// The real page, opened with an old saved state, read off the screen.
    func testTheOpenPageMovesWithThePlayerThenShowsWhereTheEpisodeWasLeft() async throws {
        let (model, episodes) = try await makeModel()
        AppModel.current = model
        let playback = try XCTUnwrap(model.playback)
        await playback.load(episode: episodes[0])
        await playback.seek(to: 600)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            EpisodeDetailView(episodeWithState: EpisodeWithPlaybackState(
                episode: episodes[0].asLegacyEpisode(),
                playbackState: PlaybackState(episodeID: episodes[0].id, position: 60, finished: false)
            ))
        }.environment(model))
        window.makeKeyAndVisible()
        self.window = window

        try await waitForText("50 min left")
        await playback.seek(to: 1_800)
        try await waitForText("30 min left")
        await playback.load(episode: episodes[1])
        await playback.seek(to: 60)
        try await Task.sleep(for: .milliseconds(300))
        try await waitForText("30 min left")
    }

    private func waitForText(_ text: String) async throws {
        let window = try XCTUnwrap(window)
        var seen: [String] = []
        for _ in 0..<20 {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            seen = try await RecognizeTextRequest().perform(on: try XCTUnwrap(image.cgImage))
                .compactMap { $0.topCandidates(1).first?.string }
            if seen.contains(where: { $0.contains(text) }) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("The page never showed “\(text)”, only \(seen)")
    }

    func testThePageFollowsThePlayerOnlyForItsOwnEpisode() async {
        let engine = AVPlayerEngine()
        let playback = Playback(engine: engine, progressStore: NoProgress(), queueSource: NoQueue())
        let episode = JimmyKit.Episode(title: "A", audioURL: nil, duration: 3_600)
        XCTAssertEqual(saved.live(for: episode.id, in: playback), saved)
        XCTAssertEqual(saved.live(for: episode.id, in: nil), saved)

        await playback.load(episode: episode)
        await playback.seek(to: 1_800)
        let live = saved.live(for: episode.id, in: playback)
        XCTAssertEqual(live, EpisodePageProgress(position: 1_800, duration: 3_600, isFinished: false))
        XCTAssertEqual(live.fraction, 0.5)
        XCTAssertEqual(live.timeLabel, "30 min left")
        XCTAssertEqual(saved.live(for: UUID(), in: playback), saved)
    }

    func testAPausedEpisodeNearItsEndIsPlayedAndARestoredFinishedOneStaysPlayed() async {
        let playback = Playback(engine: AVPlayerEngine(), progressStore: NoProgress(), queueSource: NoQueue())
        let episode = JimmyKit.Episode(title: "A", audioURL: nil, duration: 100)
        await playback.load(episode: episode)
        let finished = EpisodePageProgress(position: 0, duration: 100, isFinished: true)
        XCTAssertEqual(finished.live(for: episode.id, in: playback).timeLabel, "Played")

        await playback.seek(to: 50)
        XCTAssertEqual(finished.live(for: episode.id, in: playback).fraction, 0.5)
        await playback.seek(to: 97)
        XCTAssertEqual(finished.live(for: episode.id, in: playback).timeLabel, "Played")
        XCTAssertNil(finished.live(for: episode.id, in: playback).fraction)
    }

    func testLabelsForEpisodesWithNoLengthOrNotStarted() {
        XCTAssertNil(EpisodePageProgress(position: 10, duration: nil, isFinished: false).timeLabel)
        XCTAssertNil(EpisodePageProgress(position: 10, duration: nil, isFinished: false).fraction)
        let unstarted = EpisodePageProgress(position: 0, duration: 3_480, isFinished: false)
        XCTAssertEqual(unstarted.timeLabel, "58 min")
        XCTAssertNil(unstarted.fraction)
        XCTAssertEqual(EpisodePageProgress(position: 200, duration: 100, isFinished: false).fraction, 1)
    }

    /// The page reads stored progress when its episode leaves the player, so it must be saved by then.
    func testProgressIsStoredByTheTimeAnotherEpisodeIsInThePlayer() async throws {
        let (model, episodes) = try await makeModel()
        let playback = try XCTUnwrap(model.playback)
        await playback.load(episode: episodes[0])
        await playback.seek(to: 1_200)

        let left = expectation(description: "the first episode left the player")
        withObservationTracking { _ = playback.currentEpisode } onChange: { left.fulfill() }
        let progress = Task {
            await fulfillment(of: [left])
            return await model.progress(for: episodes[0].id)
        }
        await playback.load(episode: episodes[1])
        let stored = await progress.value
        XCTAssertEqual(stored?.position, 1_200)
        XCTAssertEqual(saved.live(for: episodes[0].id, in: playback), saved)
    }

    /// A model with two stored hour-long episodes that have no audio, so nothing plays or loads.
    private func makeModel() async throws -> (AppModel, [JimmyKit.Episode]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EpisodePageProgressTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path)
        let store = try XCTUnwrap(model.readyStore)
        let podcastID = UUID()
        let episodes = ["A", "B"].map { JimmyKit.Episode(podcastID: podcastID, title: $0, audioURL: nil, duration: 3_600) }
        try await store.pool.write { db in
            try db.execute(
                sql: "INSERT INTO podcasts (id, title, author, description, feedURL, cleanTitle) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [podcastID.uuidString, "Show", "Author", "", "https://example.com/feed.xml", "Show"]
            )
            for episode in episodes {
                try db.execute(
                    sql: """
                        INSERT INTO episodes (id, podcastID, title, played, isNew, playbackPosition, page)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [episode.id.uuidString, podcastID.uuidString, episode.title, false, true, 0.0, 1]
                )
            }
        }
        return (model, episodes)
    }
}

private struct NoProgress: ProgressStore {
    func loadProgress(for episodeID: UUID) async -> JimmyKit.Progress? { nil }
    func saveProgress(_ progress: JimmyKit.Progress) async {}
}

private struct NoQueue: QueueSource {
    func episode(after episodeID: UUID?) async -> JimmyKit.Episode? { nil }
    func removeFinished(_ episodeID: UUID) async {}
}
