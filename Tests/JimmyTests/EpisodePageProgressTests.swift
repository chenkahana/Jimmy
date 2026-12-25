import AVFoundation
import GRDB
@testable import JimmyKit
import XCTest
@testable import Jimmy

/// An episode's page follows the player while it holds that episode, and shows the saved state otherwise.
@MainActor
final class EpisodePageProgressTests: XCTestCase {
    private let saved = EpisodePageProgress(position: 600, duration: 3_600, isFinished: false)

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
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EpisodePageProgressTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path)
        let store = try XCTUnwrap(model.readyStore)
        let playback = try XCTUnwrap(model.playback)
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
}

private struct NoProgress: ProgressStore {
    func loadProgress(for episodeID: UUID) async -> JimmyKit.Progress? { nil }
    func saveProgress(_ progress: JimmyKit.Progress) async {}
}

private struct NoQueue: QueueSource {
    func episode(after episodeID: UUID?) async -> JimmyKit.Episode? { nil }
    func removeFinished(_ episodeID: UUID) async {}
}
