import CarPlay
import JimmyKit
import XCTest
@testable import Jimmy

/// `CarPlaySession` against a fake interface controller: root and tab setup, list limits, and the
/// races a car produces (quick taps, back or disconnect while a list is loading).
@MainActor
final class CarPlaySessionTests: XCTestCase {
    // XCTest makes a fresh instance for every test, so these start clean each time.
    private lazy var controller = FakeInterfaceController()
    private var plays: [UUID] = []
    /// The episode the fake player names, set before it tries to install anything, as `Playback` does.
    private var selectedID: UUID?
    /// What the fake player reports as playing.
    private var playingID: UUID?
    /// Episodes `play` names but installs no media item for, like a missing audio URL.
    private var notInstalled: Set<UUID> = []
    private var episodeFetch: Gate?
    private var playGate: Gate?

    // MARK: - Fixtures

    private func makePodcast() -> JimmyKit.Podcast {
        JimmyKit.Podcast(
            title: "Show", cleanTitle: "Show", author: "Host",
            feedURL: URL(fileURLWithPath: "/feed.xml")
        )
    }

    private func rows(_ count: Int) -> [AppModel.CarPlayEpisodeRow] {
        (0..<count).map { index in
            let episode = JimmyKit.Episode(podcastID: nil, title: "Episode \(index)", duration: 60)
            return AppModel.CarPlayEpisodeRow(episode: episode, title: episode.title, subtitle: "1 min")
        }
    }

    private func makeSession(
        queue: [AppModel.CarPlayEpisodeRow] = [],
        library: [JimmyKit.Podcast] = [],
        episodes: [AppModel.CarPlayEpisodeRow] = [],
        listItems: Int = 100,
        tabs: Int = 4
    ) -> CarPlaySession {
        let source = CarPlaySession.DataSource(
            queueRows: { queue },
            libraryRows: { AppModel.carPlayLibraryRows(podcasts: library) },
            episodeRows: { [weak self] _ in
                await self?.episodeFetch?.wait()
                return episodes
            },
            playingEpisodeID: { [weak self] in self?.playingID },
            play: { [weak self] episode in
                guard let self else { return false }
                self.plays.append(episode.id)
                self.selectedID = episode.id
                await self.playGate?.wait()
                return !self.notInstalled.contains(episode.id)
            }
        )
        return CarPlaySession(
            interfaceController: controller,
            source: source,
            limits: .init(listItems: listItems, tabs: tabs),
            nowPlayingTemplate: controller.nowPlaying
        )
    }

    private func itemCount(_ template: CPListTemplate) -> Int {
        template.sections.reduce(0) { $0 + $1.items.count }
    }

    // MARK: - Root and tabs

    func testRootIsATabBarOfQueueAndLibraryWithoutNowPlaying() async throws {
        let session = makeSession()
        session.start()

        let root = try XCTUnwrap(controller.templates.first as? CPTabBarTemplate)
        XCTAssertEqual(controller.templates.count, 1)
        XCTAssertTrue(root.templates.elementsEqual([session.queueTemplate, session.libraryTemplate], by: ===))
        XCTAssertTrue(session.isRootInstalled)
    }

    func testTabsRespectTheVehicleTabLimit() async throws {
        let session = makeSession(tabs: 1)
        session.start()

        let root = try XCTUnwrap(controller.templates.first as? CPTabBarTemplate)
        XCTAssertEqual(root.templates.count, 1)
    }

    func testRejectedRootBlocksNavigation() async {
        controller.acceptsRoot = false
        let session = makeSession(library: [makePodcast()], episodes: rows(2))
        session.start()

        XCTAssertFalse(session.isRootInstalled)
        let opened = await session.openEpisodes(of: makePodcast())
        XCTAssertFalse(opened)
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testEmptyStoreGivesEmptyListsWithEmptyViewText() async {
        let session = makeSession()
        session.start()

        XCTAssertEqual(itemCount(session.queueTemplate), 0)
        XCTAssertEqual(itemCount(session.libraryTemplate), 0)
        XCTAssertFalse(session.queueTemplate.emptyViewTitleVariants.isEmpty)
        XCTAssertFalse(session.libraryTemplate.emptyViewTitleVariants.isEmpty)
    }

    // MARK: - List bounds

    func testListsAreCappedAtTheVehicleItemLimit() async throws {
        let library = (0..<10).map { _ in makePodcast() }
        let session = makeSession(queue: rows(10), library: library, episodes: rows(10), listItems: 3)
        session.start()
        controller.select(session.libraryTemplate)

        XCTAssertEqual(itemCount(session.queueTemplate), 3)
        XCTAssertEqual(itemCount(session.libraryTemplate), 3)
        let opened = await session.openEpisodes(of: makePodcast())
        XCTAssertTrue(opened)
        let pushed = try XCTUnwrap(controller.pushes.last as? CPListTemplate)
        XCTAssertEqual(itemCount(pushed), 3)
    }

    // MARK: - Library -> episodes

    func testSecondOpenWhileTheFirstIsLoadingIsRejected() async {
        let gate = Gate()
        episodeFetch = gate
        let session = makeSession(episodes: rows(2))
        session.start()
        controller.select(session.libraryTemplate)

        let first = Task { await session.openEpisodes(of: makePodcast()) }
        await gate.untilWaiting()
        let second = await session.openEpisodes(of: makePodcast())
        gate.open()
        let firstOpened = await first.value

        XCTAssertFalse(second)
        XCTAssertTrue(firstOpened)
        XCTAssertEqual(controller.pushes.count, 1)
    }

    func testFetchThatFinishesAfterDisconnectIsDropped() async {
        let gate = Gate()
        episodeFetch = gate
        let session = makeSession(episodes: rows(2))
        session.start()
        controller.select(session.libraryTemplate)

        let open = Task { await session.openEpisodes(of: makePodcast()) }
        await gate.untilWaiting()
        session.end()
        gate.open()
        let opened = await open.value

        XCTAssertFalse(opened)
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testFetchThatFinishesAfterLeavingLibraryIsDropped() async {
        let gate = Gate()
        episodeFetch = gate
        let session = makeSession(episodes: rows(2))
        session.start()
        controller.select(session.libraryTemplate)

        let open = Task { await session.openEpisodes(of: makePodcast()) }
        await gate.untilWaiting()
        controller.select(session.queueTemplate)
        gate.open()
        let opened = await open.value

        XCTAssertFalse(opened)
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testFetchThatOutlivesLeavingAndReturningToLibraryIsDropped() async {
        let gate = Gate()
        episodeFetch = gate
        let session = makeSession(episodes: rows(2))
        session.start()
        controller.select(session.libraryTemplate)

        let open = Task { await session.openEpisodes(of: makePodcast()) }
        await gate.untilWaiting()
        controller.select(session.queueTemplate)
        controller.select(session.libraryTemplate)
        gate.open()
        let opened = await open.value

        XCTAssertFalse(opened, "the driver left Library, so this fetch no longer answers a tap on screen")
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testPlayingMarkerFollowsPlaybackThatChangedDuringTheListPush() async throws {
        let pushGate = Gate()
        controller.pushGate = pushGate
        let episodes = rows(2)
        let session = makeSession(episodes: episodes)
        session.start()
        controller.select(session.libraryTemplate)

        let open = Task { await session.openEpisodes(of: makePodcast()) }
        await pushGate.untilWaiting()
        playingID = episodes[1].episode.id
        pushGate.open()
        let opened = await open.value

        XCTAssertTrue(opened)
        let pushed = try XCTUnwrap(controller.pushes.last as? CPListTemplate)
        let items = try XCTUnwrap(pushed.sections.first?.items as? [CPListItem])
        XCTAssertEqual(items.map(\.isPlaying), [false, true])
    }

    func testShowWithNoEpisodesPushesAnEmptyList() async throws {
        let session = makeSession(episodes: [])
        session.start()
        controller.select(session.libraryTemplate)

        let opened = await session.openEpisodes(of: makePodcast())
        XCTAssertTrue(opened)
        let pushed = try XCTUnwrap(controller.pushes.last as? CPListTemplate)
        XCTAssertEqual(itemCount(pushed), 0)
        XCTAssertFalse(pushed.emptyViewTitleVariants.isEmpty)
    }

    func testRowHandlersCompleteExactlyOnce() async throws {
        let session = makeSession(queue: rows(1), library: [makePodcast()], episodes: rows(1))
        session.start()
        controller.select(session.libraryTemplate)
        let showRow = try XCTUnwrap(session.libraryTemplate.sections.first?.items.first as? CPListItem)
        let episodeRow = try XCTUnwrap(session.queueTemplate.sections.first?.items.first as? CPListItem)

        await assertCompletesOnce(showRow)
        XCTAssertEqual(controller.pushes.count, 1)
        await assertCompletesOnce(episodeRow)
        XCTAssertEqual(plays.count, 1)
        session.end()
        await assertCompletesOnce(episodeRow)
        await assertCompletesOnce(showRow)
    }

    /// Fires the row's handler and checks its completion runs once and never again.
    private func assertCompletesOnce(_ item: CPListItem, file: StaticString = #filePath, line: UInt = #line) async {
        let first = expectation(description: "completion")
        let second = expectation(description: "second completion")
        second.isInverted = true
        var calls = 0
        item.handler?(item) {
            calls += 1
            (calls == 1 ? first : second).fulfill()
        }
        await fulfillment(of: [first], timeout: 2)
        await fulfillment(of: [second], timeout: 0.3)
        XCTAssertEqual(calls, 1, file: file, line: line)
    }
}

// MARK: - Playing

extension CarPlaySessionTests {
    func testTapPlaysThenShowsNowPlayingOnce() async {
        let episode = rows(1)[0].episode
        let session = makeSession()
        session.start()

        await session.play(episode)
        await session.play(episode)

        XCTAssertEqual(plays, [episode.id, episode.id])
        XCTAssertEqual(controller.pushes.filter { $0 === controller.nowPlaying }.count, 1)
    }

    func testBurstOfTapsPlaysTheFirstAndTheLast() async {
        let gate = Gate()
        playGate = gate
        let episodes = rows(3).map(\.episode)
        let session = makeSession()
        session.start()

        session.requestPlay(episodes[0])
        await gate.untilWaiting()
        session.requestPlay(episodes[1])
        let last = session.requestPlay(episodes[2])
        playGate = nil
        gate.open()
        await last.value

        XCTAssertEqual(plays, [episodes[0].id, episodes[2].id])
        XCTAssertEqual(controller.pushes.filter { $0 === controller.nowPlaying }.count, 1)
    }

    func testNowPlayingIsNotPushedWhenTheIDMatchesButNoItemWasInstalled() async {
        let episode = rows(1)[0].episode
        notInstalled = [episode.id]
        let session = makeSession()
        session.start()

        await session.play(episode)

        XCTAssertEqual(selectedID, episode.id, "the player names the episode")
        XCTAssertTrue(controller.pushes.isEmpty, "but nothing was installed, so no Now Playing")
    }

    func testNowPlayingIsPushedWhenThisRequestInstalledItsItem() async {
        let episode = rows(1)[0].episode
        let session = makeSession()
        session.start()

        await session.play(episode)

        XCTAssertEqual(controller.pushes.count, 1)
        XCTAssertTrue(controller.pushes.first === controller.nowPlaying)
    }

    func testStaleRequestThatInstalledDoesNotShowNowPlayingForANewerOneThatDidnt() async {
        let gate = Gate()
        playGate = gate
        let episodes = rows(2).map(\.episode)
        let session = makeSession()
        session.start()

        session.requestPlay(episodes[0])
        await gate.untilWaiting()
        let newer = session.requestPlay(episodes[1])
        playGate = nil
        notInstalled = [episodes[1].id]
        gate.open()
        await newer.value

        XCTAssertEqual(plays, [episodes[0].id, episodes[1].id])
        XCTAssertTrue(controller.pushes.isEmpty, "the stale request's install doesn't count for the newer tap")
    }

    func testNowPlayingWaitsOutAnEpisodeListThatIsStillOpening() async {
        let gate = Gate()
        episodeFetch = gate
        let session = makeSession(episodes: rows(1))
        session.start()
        controller.select(session.libraryTemplate)

        let open = Task { await session.openEpisodes(of: makePodcast()) }
        await gate.untilWaiting()
        await session.play(rows(1)[0].episode)
        gate.open()
        let opened = await open.value

        XCTAssertTrue(opened)
        XCTAssertEqual(controller.pushes.count, 1, "only the episode list, no Now Playing racing it")
    }

    func testTapStillWaitingWhenTheSessionEndsIsSkipped() async {
        let gate = Gate()
        playGate = gate
        let episodes = rows(2).map(\.episode)
        let session = makeSession()
        session.start()

        let first = session.requestPlay(episodes[0])
        await gate.untilWaiting()
        let waiting = session.requestPlay(episodes[1])
        session.end()
        playGate = nil
        gate.open()
        await first.value
        await waiting.value

        XCTAssertEqual(plays, [episodes[0].id], "the load already in the player finishes; the waiting tap is skipped")
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testNoPlayOrNowPlayingAfterDisconnect() async {
        let session = makeSession()
        session.start()
        session.end()

        await session.play(rows(1)[0].episode)

        XCTAssertTrue(plays.isEmpty)
        XCTAssertTrue(controller.pushes.isEmpty)
    }

    func testNowPlayingIsNotPushedPastTheTemplateDepthLimit() async {
        let session = makeSession()
        session.start()
        controller.fill(toDepth: 5)

        await session.play(rows(1)[0].episode)

        XCTAssertFalse(controller.pushes.contains { $0 === controller.nowPlaying })
    }
}
