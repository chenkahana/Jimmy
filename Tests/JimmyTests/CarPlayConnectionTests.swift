import CarPlay
import JimmyKit
import XCTest
@testable import Jimmy

/// `CarPlayManager` across connects and disconnects: when the root is requested, what CarPlay's
/// late or failed answers do, and taps that cross a reconnect.
@MainActor
final class CarPlayConnectionTests: XCTestCase {
    private let nowPlaying = CPListTemplate(title: "Now Playing stand-in", sections: [])
    private var queue: [AppModel.CarPlayEpisodeRow] = []
    private var plays: [UUID] = []
    private var finishedPlays: [UUID] = []
    private var playGate: Gate?
    private var onPlay: ((UUID) -> Void)?

    private lazy var manager = CarPlayManager { [unowned self] controller, playOrder in
        CarPlaySession(
            interfaceController: controller,
            source: source,
            limits: .init(listItems: 100, tabs: 4),
            nowPlayingTemplate: nowPlaying,
            playOrder: playOrder
        )
    }

    private var source: CarPlaySession.DataSource {
        CarPlaySession.DataSource(
            queueRows: { [weak self] in self?.queue ?? [] },
            libraryRows: { [] },
            episodeRows: { _ in [] },
            playingEpisodeID: { nil },
            play: { [weak self] episode in
                guard let self else { return false }
                self.plays.append(episode.id)
                self.onPlay?(episode.id)
                await self.playGate?.wait()
                self.finishedPlays.append(episode.id)
                return true
            }
        )
    }

    private func episode(_ title: String) -> JimmyKit.Episode {
        JimmyKit.Episode(podcastID: nil, title: title, duration: 60)
    }

    private func itemCount(_ template: CPListTemplate) -> Int {
        template.sections.reduce(0) { $0 + $1.items.count }
    }

    private func nowPlayingPushes(on controller: FakeInterfaceController) -> Int {
        controller.pushes.filter { $0 === nowPlaying }.count
    }

    // MARK: - Root installation

    func testConnectRequestsTheRootBeforeReturning() throws {
        let controller = FakeInterfaceController()
        controller.holdsRootAnswer = true

        manager.connect(controller)

        XCTAssertEqual(controller.rootRequests.count, 1, "the root must be requested inside didConnect")
        XCTAssertTrue(controller.rootRequests.first is CPTabBarTemplate)
        let session = try XCTUnwrap(manager.session)
        XCTAssertFalse(session.isRootInstalled, "nothing runs until CarPlay answers")

        controller.answerRoot(installed: true)
        XCTAssertTrue(session.isRootInstalled)
    }

    func testListsCatchUpWithChangesMadeWhileCarPlayWasAnswering() throws {
        let controller = FakeInterfaceController()
        controller.holdsRootAnswer = true
        manager.connect(controller)
        let session = try XCTUnwrap(manager.session)

        let row = episode("Queued while connecting")
        queue = [AppModel.CarPlayEpisodeRow(episode: row, title: row.title, subtitle: "1 min")]
        XCTAssertEqual(itemCount(session.queueTemplate), 0)
        controller.answerRoot(installed: true)

        XCTAssertEqual(itemCount(session.queueTemplate), 1)
    }

    func testNothingNavigatesBeforeCarPlayAnswers() async throws {
        let controller = FakeInterfaceController()
        controller.holdsRootAnswer = true
        manager.connect(controller)
        let session = try XCTUnwrap(manager.session)
        controller.select(session.libraryTemplate)

        let opened = await session.openEpisodes(of: makePodcast())
        await session.play(episode("Early tap"))

        XCTAssertFalse(opened, "the root is on screen but CarPlay hasn't confirmed it")
        XCTAssertTrue(controller.pushes.isEmpty, "no list or Now Playing on a root CarPlay hasn't installed")
    }

    func testFailedRootAnswerLeavesTheSessionInert() async throws {
        let controller = FakeInterfaceController()
        controller.holdsRootAnswer = true
        manager.connect(controller)
        let session = try XCTUnwrap(manager.session)

        controller.answerRoot(installed: false, error: CocoaError(.featureUnsupported))
        controller.select(session.libraryTemplate)
        let opened = await session.openEpisodes(of: makePodcast())
        await session.play(episode("Tap"))

        XCTAssertFalse(session.isRootInstalled)
        XCTAssertFalse(opened)
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testRootAnswerArrivingAfterDisconnectIsIgnored() throws {
        let controller = FakeInterfaceController()
        controller.holdsRootAnswer = true
        manager.connect(controller)
        let session = try XCTUnwrap(manager.session)

        manager.disconnect(controller)
        controller.answerRoot(installed: true)

        XCTAssertNil(manager.session)
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.isRootInstalled)
    }

    func testStaleRootAnswerFromAnEarlierConnectionLeavesTheNewOneAlone() throws {
        let old = FakeInterfaceController()
        old.holdsRootAnswer = true
        manager.connect(old)
        let oldSession = try XCTUnwrap(manager.session)
        let new = FakeInterfaceController()
        new.holdsRootAnswer = true
        manager.connect(new)
        let newSession = try XCTUnwrap(manager.session)

        old.answerRoot(installed: true)
        XCTAssertFalse(oldSession.isRootInstalled)
        XCTAssertFalse(newSession.isRootInstalled)

        new.answerRoot(installed: true)
        XCTAssertTrue(newSession.isRootInstalled)
        XCTAssertFalse(oldSession.isRootInstalled)
    }

    // MARK: - Reconnect

    func testTapOnANewConnectionWaitsForALoadTheOldOneAlreadyStarted() async throws {
        let gate = Gate()
        playGate = gate
        let first = episode("Tapped before the reconnect")
        let second = episode("Tapped after it")
        let old = FakeInterfaceController()
        manager.connect(old)
        let oldTap = try XCTUnwrap(manager.session).requestPlay(first)
        await gate.untilWaiting()

        let new = FakeInterfaceController()
        manager.connect(new)
        let newTap = try XCTUnwrap(manager.session).requestPlay(second)
        await Task.yield()
        XCTAssertEqual(plays, [first.id], "the new tap waits for the load already in the player")

        playGate = nil
        gate.open()
        await oldTap.value
        await newTap.value

        XCTAssertEqual(plays, [first.id, second.id])
        XCTAssertEqual(finishedPlays, [first.id, second.id], "the older load finished, it wasn't cut off")
        XCTAssertEqual(nowPlayingPushes(on: old), 0, "the ended connection shows nothing")
        XCTAssertEqual(nowPlayingPushes(on: new), 1)
    }

    func testLoadThatFinishesAfterDisconnectShowsNoNowPlaying() async throws {
        let gate = Gate()
        playGate = gate
        let old = FakeInterfaceController()
        manager.connect(old)
        // Kept alive, as a lingering CarPlay callback would.
        let oldSession = try XCTUnwrap(manager.session)
        let tap = oldSession.requestPlay(episode("Loading at disconnect"))
        await gate.untilWaiting()

        manager.disconnect(old)
        playGate = nil
        gate.open()
        await tap.value

        XCTAssertEqual(finishedPlays.count, 1, "the load already in the player isn't cut off")
        XCTAssertEqual(nowPlayingPushes(on: old), 0)
        XCTAssertFalse(oldSession.isActive)
    }

    func testLateTapOnAnEndedConnectionDoesNotSupersedeATapOnTheNewOne() async throws {
        let gate = Gate()
        playGate = gate
        let first = episode("Loading during the reconnect")
        let second = episode("Tapped on the new connection")
        let late = episode("Late row callback on the old connection")
        manager.connect(FakeInterfaceController())
        let oldSession = try XCTUnwrap(manager.session)
        let firstTap = oldSession.requestPlay(first)
        await gate.untilWaiting()

        let new = FakeInterfaceController()
        manager.connect(new)
        let secondTap = try XCTUnwrap(manager.session).requestPlay(second)
        let lateTap = oldSession.requestPlay(late)
        playGate = nil
        gate.open()
        await firstTap.value
        await secondTap.value
        await lateTap.value

        XCTAssertEqual(plays, [first.id, second.id], "the late callback takes no turn and supersedes nothing")
        XCTAssertEqual(nowPlayingPushes(on: new), 1)
    }

    func testNowPlayingPendingOnTheOldControllerDoesNotHoldUpTheNextLoad() async throws {
        let pushGate = Gate()
        let old = FakeInterfaceController()
        old.pushGate = pushGate
        manager.connect(old)
        let first = episode("Played before the reconnect")
        let oldTap = try XCTUnwrap(manager.session).requestPlay(first)
        await pushGate.untilWaiting()
        XCTAssertEqual(finishedPlays, [first.id], "its load and queue write are done; only the push is pending")

        let new = FakeInterfaceController()
        manager.connect(new)
        let second = episode("Tapped on the new connection")
        let secondLoads = expectation(description: "the second load starts while the old push is pending")
        onPlay = { if $0 == second.id { secondLoads.fulfill() } }
        let newTap = try XCTUnwrap(manager.session).requestPlay(second)
        await fulfillment(of: [secondLoads], timeout: 2)
        pushGate.open()
        await oldTap.value
        await newTap.value

        XCTAssertEqual(finishedPlays, [first.id, second.id])
        XCTAssertEqual(nowPlayingPushes(on: new), 1)
    }

    private func makePodcast() -> JimmyKit.Podcast {
        JimmyKit.Podcast(
            title: "Show", cleanTitle: "Show", author: "Host",
            feedURL: URL(fileURLWithPath: "/feed.xml")
        )
    }
}
