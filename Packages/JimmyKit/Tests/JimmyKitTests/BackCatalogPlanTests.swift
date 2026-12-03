import XCTest
@testable import JimmyKit

final class BackCatalogPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let podcastID = UUID()

    private func episode(daysAgo: Double?) -> Episode {
        Episode(
            podcastID: podcastID,
            title: "E",
            publishedDate: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
        )
    }

    func testOnlyEpisodesOlderThanSevenDaysArePlayed() {
        let old = episode(daysAgo: 30), edge = episode(daysAgo: 8), fresh = episode(daysAgo: 2), undated = episode(daysAgo: nil)
        let plan = HistoryPlan.backCatalog(episodes: [old, edge, fresh, undated], now: now)
        XCTAssertEqual(plan.actions, [.markPlayed(old.id), .markPlayed(edge.id)])
        XCTAssertEqual(plan.playedCount, 2)
    }

    func testExistingProgressIsLeftAlone() {
        let old = episode(daysAgo: 30)
        let progress = Progress(episodeID: old.id, position: 40, duration: 100, updatedAt: now)
        let plan = HistoryPlan.backCatalog(episodes: [old], existing: [old.id: progress], now: now)
        XCTAssertTrue(plan.actions.isEmpty)
    }

    func testShowsAlreadyInTheLibraryAreNeverTouched() {
        let fresh = UUID(), known = UUID(), withHistory = UUID()
        let shows = HistoryPlan.backCatalogShows(
            added: [fresh, known, withHistory],
            alreadyInLibrary: [known],
            withHistory: [withHistory]
        )
        XCTAssertEqual(shows, [fresh])
    }
}
