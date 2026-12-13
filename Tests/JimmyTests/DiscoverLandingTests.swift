import XCTest
@testable import Jimmy
import JimmyKit

/// What Discover's landing page builds from the chart and the listener's follows.
final class DiscoverLandingTests: XCTestCase {
    private func show(_ id: Int, _ genre: String) -> PodcastSearchResult {
        PodcastSearchResult(
            id: id, title: "Show \(id)", author: "Author \(id)",
            feedURL: URL(string: "https://example.com/\(id).xml")!, // swiftlint:disable:this force_unwrapping
            artworkURL: nil, description: nil, genre: genre, trackCount: 10
        )
    }

    private func key(_ id: Int) -> String {
        FeedURLNormalizer.key(for: show(id, "").feedURL)
    }

    /// Ranks 1–12: News, Comedy, Science, News, Comedy, Science, ...
    private var chart: [PodcastSearchResult] {
        let genres = ["News", "Comedy", "Science"]
        return (1...12).map { show($0, genres[($0 - 1) % 3]) }
    }

    func testFeaturedIsTheTopThreeUnfollowedShowsWithTheirChartRanks() {
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [key(1), key(3)])

        XCTAssertEqual(landing.featured.map(\.id), [2, 4, 5])
        XCTAssertEqual(landing.featured.map(\.rank), [2, 4, 5])
    }

    func testChartRanksSurviveAPartlyLoadedChart() {
        // Only ranks 11–12 have been looked up so far, and rank 13 failed: positions must not become ranks.
        let partial = [show(11, "News"), show(12, "Comedy"), show(14, "Science")]
        let ranks = [11: 11, 12: 12, 13: 13, 14: 14]
        let landing = DiscoverLanding(charts: partial, chartRanks: ranks, followedFeedKeys: [])

        XCTAssertEqual(landing.featured.map(\.rank), [11, 12, 14])
        XCTAssertEqual(landing.chart(topic: "Comedy").map(\.rank), [12])
    }

    func testPinnedFeaturesSurviveAFollowFromTheHero() {
        let first = DiscoverLanding(charts: chart, followedFeedKeys: [])
        let afterFollow = DiscoverLanding(
            charts: chart, followedFeedKeys: [key(1)], pinnedFeatureIDs: first.featured.map(\.id)
        )

        XCTAssertEqual(afterFollow.featured.map(\.id), [1, 2, 3])
    }

    func testPinnedFeaturesAreDroppedWhenTheChartNoLongerHasThem() {
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [], pinnedFeatureIDs: [1, 99, 2])

        XCTAssertEqual(landing.featured.map(\.id), [1, 2, 3])
    }

    func testColdStartHasNoPersonalShelf() {
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [])

        XCTAssertFalse(landing.shelves.contains {
            if case .becauseYouFollow = $0.kind { return true } else { return false }
        })
    }

    func testPersonalShelfNamesTheFollowedShowAndSkipsFeaturedAndFollowed() throws {
        // Follows rank 3 (Science). Featured takes 1, 2, 4; the Science shelf is 6, 9, 12.
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [key(3)])
        let shelf = try XCTUnwrap(landing.shelves.first)

        XCTAssertEqual(shelf.kind, .becauseYouFollow(showTitle: "Show 3", topic: "Science"))
        XCTAssertEqual(shelf.shows.map(\.id), [6, 9, 12])
    }

    func testPersonalShelfNeedsEnoughShows() {
        // Only two other Science shows remain after featuring, so no shelf claims to be "because you follow".
        let short = Array(chart.prefix(9))
        let landing = DiscoverLanding(charts: short, followedFeedKeys: [key(3)])

        XCTAssertFalse(landing.shelves.contains { $0.kind == .becauseYouFollow(showTitle: "Show 3", topic: "Science") })
    }

    func testTopicShelfTakesOneUnusedShowPerTopicInChartOrder() throws {
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [])
        let shelf = try XCTUnwrap(landing.shelves.first { $0.kind == .topOfEachTopic })

        // Featured holds 1, 2, 3, so each topic's next show appears.
        XCTAssertEqual(shelf.shows.map(\.id), [4, 5, 6])
        XCTAssertEqual(shelf.shows.map(\.show.genre), ["News", "Comedy", "Science"])
    }

    func testTopicsFollowTheirBestRank() {
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [])

        XCTAssertEqual(landing.topics, ["News", "Comedy", "Science"])
    }

    func testTopicFilterKeepsWholeChartRanks() {
        let landing = DiscoverLanding(charts: chart, followedFeedKeys: [key(2)])

        XCTAssertEqual(landing.chart(topic: "Comedy").map(\.rank), [2, 5, 8, 11])
        XCTAssertEqual(landing.chart(topic: nil).count, 12)
    }

    func testEmptyChartBuildsNothing() {
        let landing = DiscoverLanding(charts: [], followedFeedKeys: [key(1)])

        XCTAssertTrue(landing.featured.isEmpty)
        XCTAssertTrue(landing.shelves.isEmpty)
        XCTAssertTrue(landing.topics.isEmpty)
    }
}
