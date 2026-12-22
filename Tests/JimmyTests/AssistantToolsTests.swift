import XCTest
@testable import Jimmy
import JimmyKit

/// Each tool's `call` should invoke the right `AssistantActions` method with the parsed
/// arguments — and `UnsubscribeTool`/`ClearQueueTool` must never act directly: they register a
/// confirmation and only `AssistantConfirmationBroker.confirmPending` performs the action.
@MainActor
final class AssistantToolsTests: XCTestCase {
    func testPlayEpisodeToolPlaysTheMatchingEpisode() async throws {
        let actions = FakeAssistantActions()
        let episode = JimmyKit.Episode.fixture(title: "The Daily: November 11")
        actions.episodesToReturn = [episode]
        let tool = PlayEpisodeTool(actions: actions)

        let result = try await tool.call(arguments: PlayEpisodeArguments(query: "Daily"))

        XCTAssertEqual(actions.playedEpisodes, [episode])
        XCTAssertTrue(result.contains(episode.title))
    }

    func testPlayEpisodeToolReportsNoMatchWithoutPlaying() async throws {
        let actions = FakeAssistantActions()
        let tool = PlayEpisodeTool(actions: actions)

        let result = try await tool.call(arguments: PlayEpisodeArguments(query: "Nonexistent Show"))

        XCTAssertTrue(actions.playedEpisodes.isEmpty)
        XCTAssertTrue(result.lowercased().contains("couldn't find"))
    }

    func testQueueEpisodeToolQueuesWithThePlayNextFlag() async throws {
        let actions = FakeAssistantActions()
        let episode = JimmyKit.Episode.fixture(title: "Episode 42")
        actions.episodesToReturn = [episode]
        let tool = QueueEpisodeTool(actions: actions)

        _ = try await tool.call(arguments: QueueEpisodeArguments(query: "Episode 42", playNext: true))

        XCTAssertEqual(actions.queuedEpisodes.count, 1)
        XCTAssertEqual(actions.queuedEpisodes.first?.episode, episode)
        XCTAssertEqual(actions.queuedEpisodes.first?.playNext, true)
    }

    func testQueueEpisodeToolAddsToTheEndWhenNotPlayNext() async throws {
        let actions = FakeAssistantActions()
        let episode = JimmyKit.Episode.fixture(title: "Episode 42")
        actions.episodesToReturn = [episode]
        let tool = QueueEpisodeTool(actions: actions)

        _ = try await tool.call(arguments: QueueEpisodeArguments(query: "Episode 42", playNext: false))

        XCTAssertEqual(actions.queuedEpisodes.first?.playNext, false)
    }

    func testQueueEpisodeToolAddsNewestFromTheRequestedShowWithoutChangingPlayback() async throws {
        let actions = FakeAssistantActions()
        let money = JimmyKit.Podcast.fixture(title: "Planet Money")
        let older = JimmyKit.Episode.fixture(title: "Older", podcastID: money.id, publishedDate: Date(timeIntervalSince1970: 100))
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: money.id, publishedDate: Date(timeIntervalSince1970: 200))
        let playing = JimmyKit.Episode.fixture(title: "From another show", publishedDate: Date(timeIntervalSince1970: 300))
        actions.podcastsToReturn = [money]
        actions.episodesToReturn = [older, playing, newest]
        actions.nowPlayingToReturn = playing
        let tool = QueueEpisodeTool(actions: actions)

        let receipt = try await tool.call(arguments: QueueEpisodeArguments(query: "the newest Planet Money episode", playNext: false))

        XCTAssertEqual(actions.queuedEpisodes.first?.episode, newest)
        XCTAssertTrue(actions.playedEpisodes.isEmpty)
        XCTAssertEqual(actions.nowPlayingEpisode(), playing)
        XCTAssertEqual(receipt, "Added \"Newest\" to the end of the queue.")
    }

    func testLatestEpisodeOfAShowFindsThatShowsNewestEpisode() {
        let money = JimmyKit.Podcast.fixture(title: "Planet Money")
        let other = JimmyKit.Podcast.fixture(title: "Other Show")
        let older = JimmyKit.Episode.fixture(title: "Older", podcastID: money.id, publishedDate: Date(timeIntervalSince1970: 100))
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: money.id, publishedDate: Date(timeIntervalSince1970: 200))
        let unrelated = JimmyKit.Episode.fixture(
            title: "With Planet Money", podcastID: other.id, publishedDate: Date(timeIntervalSince1970: 300)
        )

        for query in [
            "the latest episode of Planet Money", "newest episode from Planet Money",
            "latest from Planet Money", "latest from Planet Money episode",
            "the latest Planet Money episode"
        ] {
            let match = AssistantEpisodeMatcher.bestMatch(
                for: query, episodes: [unrelated, older, newest], podcasts: [other, money]
            )
            XCTAssertEqual(match, newest, query)
        }
    }

    func testAShowsNameMeansItsNewestEpisodeNotAnOldOneWithThatNameInItsTitle() {
        let radiolab = JimmyKit.Podcast.fixture(title: "Radiolab")
        let extra = JimmyKit.Podcast.fixture(title: "Radiolab Extra")
        let old = JimmyKit.Episode.fixture(title: "Made Up x Radiolab", podcastID: extra.id, publishedDate: Date(timeIntervalSince1970: 100))
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: radiolab.id, publishedDate: Date(timeIntervalSince1970: 200))

        for query in ["Radiolab", "the latest Radiolab episode"] {
            let match = AssistantEpisodeMatcher.bestMatch(for: query, episodes: [old, newest], podcasts: [extra, radiolab])
            XCTAssertEqual(match, newest, query)
        }
    }

    func testAnExactShowNameWinsOverOneThatDiffersOnlyByThe() {
        let daily = JimmyKit.Podcast.fixture(title: "Daily")
        let theDaily = JimmyKit.Podcast.fixture(title: "The Daily")
        let dailyNewest = JimmyKit.Episode.fixture(title: "One", podcastID: daily.id, publishedDate: Date(timeIntervalSince1970: 100))
        let theDailyNewest = JimmyKit.Episode.fixture(title: "Two", podcastID: theDaily.id, publishedDate: Date(timeIntervalSince1970: 200))

        for library in [[daily, theDaily], [theDaily, daily]] {
            for (query, expected) in [
                ("Daily", dailyNewest), ("latest episode of Daily", dailyNewest),
                ("The Daily", theDailyNewest), ("latest episode of The Daily", theDailyNewest)
            ] {
                let match = AssistantEpisodeMatcher.bestMatch(
                    for: query, episodes: [dailyNewest, theDailyNewest], podcasts: library
                )
                XCTAssertEqual(match, expected, "\(query), library order \(library.map(\.title))")
            }
        }
    }

    func testLatestEpisodeKeepsAShowNameThatEndsWithEpisode() {
        let show = JimmyKit.Podcast.fixture(title: "The Next Episode")
        let other = JimmyKit.Podcast.fixture(title: "The Next Big Thing")
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: show.id, publishedDate: Date(timeIntervalSince1970: 200))
        let unrelated = JimmyKit.Episode.fixture(title: "Unrelated", podcastID: other.id, publishedDate: Date(timeIntervalSince1970: 300))

        for query in [
            "The Next Episode", "the latest The Next Episode", "latest episode of The Next Episode",
            "latest episode of Next Episode", "latest from The Next Episode episode"
        ] {
            let match = AssistantEpisodeMatcher.bestMatch(for: query, episodes: [unrelated, newest], podcasts: [other, show])
            XCTAssertEqual(match, newest, query)
        }
    }

    func testLatestEpisodeKeepsAShowNameThatStartsWithFrom() {
        let show = JimmyKit.Podcast.fixture(title: "From the Top")
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: show.id, publishedDate: Date(timeIntervalSince1970: 200))

        for query in ["the latest From the Top episode", "latest episode of From the Top"] {
            XCTAssertEqual(AssistantEpisodeMatcher.bestMatch(for: query, episodes: [newest], podcasts: [show]), newest, query)
        }
    }

    func testLatestFromKeepsAnEpisodeWithThatExactTitle() {
        let show = JimmyKit.Podcast.fixture(title: "Planet Money")
        let titled = JimmyKit.Episode.fixture(
            title: "Latest from Planet Money", podcastID: show.id, publishedDate: Date(timeIntervalSince1970: 100)
        )
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: show.id, publishedDate: Date(timeIntervalSince1970: 200))

        XCTAssertEqual(
            AssistantEpisodeMatcher.bestMatch(for: "Latest from Planet Money", episodes: [newest, titled], podcasts: [show]), titled
        )
    }

    func testLatestFromAShowWinsOverAnEpisodeThatOnlyMentionsThoseWords() {
        let show = JimmyKit.Podcast.fixture(title: "Planet Money")
        let recap = JimmyKit.Episode.fixture(
            title: "Recap: latest from Planet Money", podcastID: UUID(), publishedDate: Date(timeIntervalSince1970: 100)
        )
        let newest = JimmyKit.Episode.fixture(title: "Newest", podcastID: show.id, publishedDate: Date(timeIntervalSince1970: 200))

        XCTAssertEqual(
            AssistantEpisodeMatcher.bestMatch(for: "latest from Planet Money", episodes: [recap, newest], podcasts: [show]), newest
        )
        // Without that show there is nothing to play.
        XCTAssertNil(AssistantEpisodeMatcher.bestMatch(for: "latest from Planet Money", episodes: [recap], podcasts: []))
    }

    func testLatestFromDoesNotMatchAShowThatOnlyContainsFrom() {
        let top = JimmyKit.Podcast.fixture(title: "From the Top")
        let episode = JimmyKit.Podcast.fixture(title: "Episode")
        let topNewest = JimmyKit.Episode.fixture(title: "One", podcastID: top.id)
        let episodeNewest = JimmyKit.Episode.fixture(title: "Two", podcastID: episode.id)
        func match(_ podcasts: [JimmyKit.Podcast]) -> JimmyKit.Episode? {
            AssistantEpisodeMatcher.bestMatch(for: "latest from episode", episodes: [topNewest, episodeNewest], podcasts: podcasts)
        }

        XCTAssertEqual(match([top, episode]), episodeNewest)
        XCTAssertNil(match([top]))
    }

    func testLatestFromNeedsTheShowsWholeName() {
        let episodes = ["All the Topics", "Over the Top", "The Daily"].map { title in
            let show = JimmyKit.Podcast.fixture(title: title)
            return (show, JimmyKit.Episode.fixture(title: "Newest", podcastID: show.id))
        }
        func match(_ query: String) -> JimmyKit.Episode? {
            AssistantEpisodeMatcher.bestMatch(for: query, episodes: episodes.map(\.1), podcasts: episodes.map(\.0))
        }

        XCTAssertNil(match("latest episode from the top"))
        XCTAssertNil(match("latest from episode"))
        XCTAssertEqual(match("latest episode of Daily"), episodes[2].1)
        XCTAssertEqual(match("latest from over the top"), episodes[1].1)
    }

    func testSearchPodcastsToolListsTheResults() async throws {
        let actions = FakeAssistantActions()
        actions.searchResultsToReturn = [
            AssistantPodcastResult(title: "Radiolab", author: "WNYC", feedURL: URL(string: "https://example.com/radiolab")!)
        ]
        let tool = SearchPodcastsTool(actions: actions)

        let result = try await tool.call(arguments: SearchPodcastsArguments(query: "Radiolab"))

        XCTAssertTrue(result.contains("Radiolab"))
    }

    func testSearchPodcastsToolReportsNoResults() async throws {
        let actions = FakeAssistantActions()
        let tool = SearchPodcastsTool(actions: actions)

        let result = try await tool.call(arguments: SearchPodcastsArguments(query: "Nothing"))

        XCTAssertTrue(result.lowercased().contains("didn't find"))
    }

    func testSubscribeToolSubscribesToTheTopSearchMatch() async throws {
        let actions = FakeAssistantActions()
        let feedURL = URL(string: "https://example.com/feed")!
        actions.searchResultsToReturn = [AssistantPodcastResult(title: "Radiolab", author: "WNYC", feedURL: feedURL)]
        let tool = SubscribeTool(actions: actions)

        let result = try await tool.call(arguments: SubscribeArguments(show: "Radiolab"))

        XCTAssertEqual(actions.subscribedFeedURLs, [feedURL])
        XCTAssertTrue(result.contains("Radiolab"))
    }

    func testSubscribeToolReportsWhenSubscribingFails() async throws {
        let actions = FakeAssistantActions()
        let feedURL = URL(string: "https://example.com/feed")!
        actions.searchResultsToReturn = [AssistantPodcastResult(title: "Radiolab", author: "WNYC", feedURL: feedURL)]
        actions.subscribeError = NSError(domain: "InternalSyntheticError", code: 73,
                                         userInfo: [NSLocalizedDescriptionKey: "private raw detail"])
        let tool = SubscribeTool(actions: actions)

        let result = try await tool.call(arguments: SubscribeArguments(show: "Radiolab"))

        XCTAssertTrue(actions.subscribedFeedURLs.isEmpty)
        XCTAssertTrue(result.lowercased().contains("couldn't subscribe"))
        XCTAssertFalse(result.contains("private raw detail"))
    }

    func testUnsubscribeToolRequestsConfirmationAndDoesNotActUntilConfirmed() async throws {
        let actions = FakeAssistantActions()
        let podcast = JimmyKit.Podcast.fixture(title: "Radiolab")
        actions.podcastsToReturn = [podcast]
        let confirmations = AssistantConfirmationBroker()
        let tool = UnsubscribeTool(actions: actions, confirmations: confirmations)

        let result = try await tool.call(arguments: UnsubscribeArguments(show: "Radiolab"))

        XCTAssertTrue(actions.unsubscribedPodcastIDs.isEmpty, "must not unsubscribe before confirmation")
        XCTAssertEqual(confirmations.pending, .unsubscribe(podcastID: podcast.id, podcastTitle: podcast.title))
        XCTAssertTrue(result.lowercased().contains("confirm"))

        await confirmations.confirmPending(using: actions)

        XCTAssertEqual(actions.unsubscribedPodcastIDs, [podcast.id])
        XCTAssertNil(confirmations.pending)
    }

    func testUnsubscribeToolReportsWhenNotSubscribed() async throws {
        let actions = FakeAssistantActions()
        let confirmations = AssistantConfirmationBroker()
        let tool = UnsubscribeTool(actions: actions, confirmations: confirmations)

        let result = try await tool.call(arguments: UnsubscribeArguments(show: "Nothing Subscribed"))

        XCTAssertNil(confirmations.pending)
        XCTAssertTrue(result.lowercased().contains("not subscribed"))
    }

    func testClearQueueToolRequestsConfirmationAndDoesNotActUntilConfirmed() async throws {
        let actions = FakeAssistantActions()
        let confirmations = AssistantConfirmationBroker()
        let tool = ClearQueueTool(confirmations: confirmations)

        let result = try await tool.call(arguments: ClearQueueArguments())

        XCTAssertEqual(actions.clearQueueCallCount, 0, "must not clear the queue before confirmation")
        XCTAssertEqual(confirmations.pending, .clearQueue)
        XCTAssertTrue(result.lowercased().contains("confirm"))

        await confirmations.confirmPending(using: actions)

        XCTAssertEqual(actions.clearQueueCallCount, 1)
        XCTAssertNil(confirmations.pending)
    }

    func testSleepTimerToolPassesMinutesOrNilForEndOfEpisode() async throws {
        let actions = FakeAssistantActions()
        let tool = SleepTimerTool(actions: actions)

        _ = try await tool.call(arguments: SleepTimerArguments(minutes: 20))
        _ = try await tool.call(arguments: SleepTimerArguments(minutes: nil))

        XCTAssertEqual(actions.sleepTimerMinutes, [20, nil])
    }

    func testWhatsPlayingToolReportsTheCurrentEpisode() async throws {
        let actions = FakeAssistantActions()
        actions.nowPlayingToReturn = JimmyKit.Episode.fixture(title: "Now Playing Episode")
        let tool = WhatsPlayingTool(actions: actions)

        let result = try await tool.call(arguments: WhatsPlayingArguments())

        XCTAssertTrue(result.contains("Now Playing Episode"))
    }

    func testWhatsPlayingToolReportsNothingPlaying() async throws {
        let actions = FakeAssistantActions()
        let tool = WhatsPlayingTool(actions: actions)

        let result = try await tool.call(arguments: WhatsPlayingArguments())

        XCTAssertTrue(result.lowercased().contains("nothing"))
    }
}
