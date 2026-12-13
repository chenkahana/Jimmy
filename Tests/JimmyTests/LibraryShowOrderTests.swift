import XCTest
import JimmyKit
@testable import Jimmy

final class LibraryShowOrderTests: XCTestCase {
    private func podcast(_ title: String, cleanTitle: String? = nil) -> JimmyKit.Podcast {
        JimmyKit.Podcast(
            title: title,
            cleanTitle: cleanTitle ?? title,
            author: "Author",
            feedURL: URL(fileURLWithPath: "/\(title).xml")
        )
    }

    /// The store hands the shows over newest-episode-first.
    private lazy var newestEpisodeFirst = [
        podcast("Zenith"),
        podcast("orchard"),
        podcast("Écoute"),
        podcast("Acorn Weekly: A Show About Acorns", cleanTitle: "Acorn")
    ]

    func testLatestEpisodeKeepsTheStoreOrder() {
        let sorted = LibraryView.ShowOrder.latestEpisode.sorted(newestEpisodeFirst)

        XCTAssertEqual(sorted.map(\.title), newestEpisodeFirst.map(\.title))
    }

    func testNameSortsCleanTitlesIgnoringCaseAndDiacritics() {
        let sorted = LibraryView.ShowOrder.name.sorted(newestEpisodeFirst)

        XCTAssertEqual(sorted.map(\.cleanTitle), ["Acorn", "Écoute", "orchard", "Zenith"])
    }

    func testNameFallsBackToTheTitleWhenTheCleanTitleIsEmpty() {
        let sorted = LibraryView.ShowOrder.name.sorted([podcast("Beta"), podcast("Alpha", cleanTitle: "")])

        XCTAssertEqual(sorted.map(\.title), ["Alpha", "Beta"])
    }

    func testLatestEpisodeIsTheDefault() {
        XCTAssertEqual(LibraryView.ShowOrder.defaultOrder, .latestEpisode)
    }
}
