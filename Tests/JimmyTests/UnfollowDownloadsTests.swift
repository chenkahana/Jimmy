import XCTest
@testable import JimmyKit
@testable import Jimmy

/// Unfollowing through `AppModel`, the path every Unfollow button, Unfollow All and Reset All Data use.
@MainActor
final class UnfollowDownloadsTests: XCTestCase {
    private var directory: URL!
    private var model: AppModel!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UnfollowDownloadsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path)
        AppModel.current = model
    }

    override func tearDown() async throws {
        AppModel.current = nil
        model = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func follow(_ name: String) async throws -> (podcast: JimmyKit.Podcast, episode: JimmyKit.Episode) {
        let store = try XCTUnwrap(model.readyStore)
        let feedURL = try XCTUnwrap(URL(string: "https://example.invalid/\(name).xml"))
        let episode = JimmyKit.Episode(title: name, audioURL: URL(string: "https://example.invalid/\(name).mp3"))
        let podcast = try await store.subscribe(
            feedURL: feedURL, parsed: ParsedFeed(podcast: .init(title: name), episodes: [episode])
        )
        let saved = try await store.episodes(podcastID: podcast.id)
        return (podcast, try XCTUnwrap(saved.first))
    }

    /// Puts a finished download in place, the way the session's delegate does.
    private func finishDownload(of episode: JimmyKit.Episode) async throws -> URL {
        let path = "Downloads/\(episode.id.uuidString).mp3"
        let file = directory.appendingPathComponent(path)
        try Data([1, 2, 3]).write(to: file)
        await model.downloads?.handleFinished(.init(episodeID: episode.id, relativePath: path, byteCount: 3))
        XCTAssertTrue(model.isDownloaded(episode.id))
        return file
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    func testUnfollowDeletesTheShowsDownloadsAndNoOthers() async throws {
        let gone = try await follow("gone"), kept = try await follow("kept")
        let goneFile = try await finishDownload(of: gone.episode)
        let keptFile = try await finishDownload(of: kept.episode)

        await model.unsubscribe(gone.podcast.id)

        XCTAssertFalse(exists(goneFile))
        XCTAssertNil(model.downloadState(for: gone.episode.id))
        XCTAssertTrue(exists(keptFile))
        XCTAssertTrue(model.isDownloaded(kept.episode.id))
    }

    func testUnfollowAllDeletesEveryDownload() async throws {
        let first = try await follow("first"), second = try await follow("second")
        let files = [try await finishDownload(of: first.episode), try await finishDownload(of: second.episode)]
        let deadline = Date().addingTimeInterval(5)
        while model.podcasts.count < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }

        await SettingsViewModel.shared.clearAllSubscriptions()

        XCTAssertFalse(files.contains(where: exists))
        let left = try await model.readyStore?.podcasts()
        XCTAssertEqual(left, [])
    }

    func testAnEpisodeKeptForTheQueueKeepsItsDownload() async throws {
        let feedURL = try XCTUnwrap(URL(string: "https://example.invalid/kept.xml"))
        let source = JimmyKit.Podcast(title: "kept", cleanTitle: "kept", author: "", feedURL: feedURL)
        let preview = JimmyKit.Episode(title: "kept", audioURL: URL(string: "https://example.invalid/kept.mp3"))
        _ = try await XCTUnwrap(model.readyStore).appendPreviewEpisode(preview, from: source)
        let followed = try await follow("kept")
        let file = try await finishDownload(of: followed.episode)

        await model.unsubscribe(followed.podcast.id)

        XCTAssertTrue(exists(file))
        XCTAssertTrue(model.isDownloaded(followed.episode.id))
    }

    func testUnfollowKeepsPlayingTheLoadedEpisodeFromItsFile() async throws {
        let show = try await follow("playing")
        let file = try await finishDownload(of: show.episode)
        await model.play(show.episode, startPlaying: false)
        XCTAssertEqual(model.playback?.currentEpisode?.id, show.episode.id)

        await model.unsubscribe(show.podcast.id)

        XCTAssertEqual(model.playback?.currentEpisode?.id, show.episode.id)
        XCTAssertTrue(exists(file))
        XCTAssertNil(model.downloadState(for: show.episode.id))
    }

    func testDownloadsFolderIsLeftOutOfBackups() throws {
        let folder = URL(fileURLWithPath: directory.path + "/Downloads", isDirectory: true)
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testFailureMessageFollowsTheSavedReasonAndGoesAwayOnRetry() async throws {
        let expected: [(DownloadFailure?, String)] = [
            (.noSpace, "Not enough space on this iPhone"),
            (.offline, "No internet connection"),
            (.notAvailable, "The audio file isn't available"),
            (.other, "The download didn't finish"),
            (nil, "The download didn't finish")
        ]
        var episodes: [JimmyKit.Episode] = []
        for (index, (reason, _)) in expected.enumerated() {
            let episode = try await follow("failing\(index)").episode
            try await model.readyStore?.saveDownload(Download(
                episodeID: episode.id, relativePath: "Downloads/\(episode.id.uuidString).mp3",
                state: .failed, failure: reason
            ))
            episodes.append(episode)
        }

        let relaunched = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path)
        await relaunched.downloads?.pendingWritesFinished()

        for (episode, (_, message)) in zip(episodes, expected) {
            XCTAssertEqual(relaunched.downloadFailureMessage(for: episode.id), message)
        }
        relaunched.download(episodes[0])
        XCTAssertNil(relaunched.downloadFailureMessage(for: episodes[0].id))
    }
}
