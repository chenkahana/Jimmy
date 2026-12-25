import AVFoundation
import GRDB
@testable import JimmyKit
import SwiftUI
import UIKit
import XCTest
@testable import Jimmy

/// Pressing Play on an episode that can't load says so, on every tab and over Now Playing, and Play
/// Next goes on to an episode that has audio. An episode with no audio address stands in for the
/// one that fails: it reports its failure at once, with no network.
@MainActor
final class PlaybackFailureTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        await AppModel.current?.playback?.stop()
        ShellStore.shared.clearPresentation()
        window?.isHidden = true
        window = nil
        AppModel.current = nil
        try await super.tearDown()
    }

    // MARK: - Play Next

    func testPlayNextSkipsEntriesWithNoAudioAndSendsTheFailedOneToTheEnd() async throws {
        let (model, episodes) = try await makeModel(hasAudio: [false, false, true, true])
        await model.play(episodes[0])
        let playback = try XCTUnwrap(model.playback)
        XCTAssertEqual(playback.failure, PlaybackFailure(episodeID: episodes[0].id, reason: .notAvailable))
        XCTAssertEqual(model.nextPlayableInQueue(after: episodes[0].id)?.id, episodes[2].id)

        await model.playNextInQueue(afterFailureOf: episodes[0].id)
        XCTAssertNil(playback.failure)
        XCTAssertEqual(playback.currentEpisode?.id, episodes[2].id)
        XCTAssertTrue(playback.isPlaying)
        try await waitUntil { model.queue.map(\.id) == [2, 1, 3, 0].map { episodes[$0].id } }
    }

    func testThereIsNoPlayNextAfterTheLastEntryWithAudio() async throws {
        let (model, episodes) = try await makeModel(hasAudio: [true, false])
        XCTAssertNil(model.nextPlayableInQueue(after: episodes[0].id))
        XCTAssertEqual(model.nextPlayableInQueue(after: UUID())?.id, episodes[0].id)
    }

    // MARK: - The message, in the app's real shell

    func testTheShellShowsTheMessageAndOffersTheNextEpisode() async throws {
        let (model, episodes) = try await makeModel(hasAudio: [false, true])
        let root = try showShell(model)
        await model.play(episodes[0])

        try await waitUntil { self.alert(over: root) != nil }
        let alert = try XCTUnwrap(alert(over: root))
        XCTAssertEqual(alert.title, "Couldn't Play “Episode 0”")
        XCTAssertEqual(alert.message, "This episode's audio isn't available right now.")
        XCTAssertEqual(Set(alert.actions.compactMap(\.title)), ["Try Again", "Play Next", "Cancel"])

        model.playback?.dismissFailure()
        try await waitUntil { self.alert(over: root) == nil }
    }

    func testWithNothingToGoOnToTheMessageOffersOnlyTryAgain() async throws {
        let (model, episodes) = try await makeModel(hasAudio: [false])
        let root = try showShell(model)
        await model.play(episodes[0])
        try await waitUntil { self.alert(over: root) != nil }
        XCTAssertEqual(Set(try XCTUnwrap(alert(over: root)).actions.compactMap(\.title)), ["Try Again", "Cancel"])
    }

    func testNowPlayingShowsTheMessageItselfOnce() async throws {
        let (model, episodes) = try await makeModel(hasAudio: [false, true])
        let root = try showShell(model)
        await model.play(episodes[0], startPlaying: false)
        ShellStore.shared.present(.nowPlaying)
        try await waitUntil { root.topPresented.map { !$0.isBeingPresented } ?? false }
        let nowPlaying = try XCTUnwrap(root.topPresented)
        XCTAssertFalse(nowPlaying is UIAlertController)

        model.playback?.play()
        try await waitUntil { self.alert(over: root) != nil }
        XCTAssertIdentical(try XCTUnwrap(alert(over: root)).presentingViewController, nowPlaying)

        // Answered here, it doesn't come back once Now Playing closes.
        model.playback?.dismissFailure()
        try await waitUntil { self.alert(over: root) == nil }
        ShellStore.shared.clearPresentation()
        try await waitUntil { root.topPresented == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(root.topPresented)
    }

    // MARK: - Helpers

    private func showShell(_ model: AppModel) throws -> UIViewController {
        AppModel.current = model
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let root = UIHostingController(rootView: AppShell()
            .environment(model)
            .environment(ShellStore.shared)
            .environment(InteractionLatencyTracker.shared))
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        return root
    }

    private func alert(over root: UIViewController) -> UIAlertController? {
        root.topPresented as? UIAlertController
    }

    /// Queued episodes in order. The audio is a local file of silence, so no network.
    private func makeModel(hasAudio: [Bool]) async throws -> (AppModel, [JimmyKit.Episode]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybackFailureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path)
        let store = try XCTUnwrap(model.readyStore)
        let audio = directory.appendingPathComponent("silence.wav")
        if hasAudio.contains(true) { try writeSilence(to: audio) }
        let podcastID = UUID()
        let episodes = hasAudio.enumerated().map { index, hasAudio in
            JimmyKit.Episode(
                podcastID: podcastID, title: "Episode \(index)",
                audioURL: hasAudio ? audio : nil
            )
        }
        try await store.pool.write { db in
            try db.execute(
                sql: "INSERT INTO podcasts (id, title, author, description, feedURL, cleanTitle) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [podcastID.uuidString, "Show", "Author", "", "https://example.com/feed.xml", "Show"]
            )
            for episode in episodes {
                try db.execute(
                    sql: """
                        INSERT INTO episodes (id, podcastID, title, audioURL, played, isNew, playbackPosition, page)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [episode.id.uuidString, podcastID.uuidString, episode.title,
                                episode.audioURL?.absoluteString, false, true, 0.0, 1]
                )
            }
        }
        for episode in episodes { await model.enqueue(episode.id) }
        try await waitUntil { model.queue.map(\.id) == episodes.map(\.id) }
        return (model, episodes)
    }

    private func writeSilence(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000 * 30))
        buffer.frameLength = buffer.frameCapacity
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private struct TimedOut: Error {}

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while !condition() {
            guard Date.now < deadline else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

private extension UIViewController {
    /// The frontmost presented controller, whichever controller in the hierarchy presented it.
    var topPresented: UIViewController? {
        var top: UIViewController?
        var next = presentedViewController
        while let current = next, !current.isBeingDismissed {
            top = current
            next = current.presentedViewController
        }
        return top
    }
}
