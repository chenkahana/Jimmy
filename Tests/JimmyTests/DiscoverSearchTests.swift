import XCTest
@testable import Jimmy
import JimmyKit

/// Discover's recent searches, and the view model's record of which query its results belong to.
final class RecentSearchesTests: XCTestCase {
    func testAddPutsNewestFirstAndDropsCaseInsensitiveDuplicate() {
        var searches = RecentSearches(storage: "")
        searches.add("Planet Money")
        searches.add("Radiolab")
        searches.add("planet money")

        XCTAssertEqual(searches.queries, ["planet money", "Radiolab"])
    }

    func testKeepsOnlyTheNewestEight() {
        var searches = RecentSearches(storage: "")
        for number in 1...10 {
            searches.add("Query \(number)")
        }

        XCTAssertEqual(searches.queries.count, RecentSearches.limit)
        XCTAssertEqual(searches.queries.first, "Query 10")
        XCTAssertEqual(searches.queries.last, "Query 3")
    }

    func testClearRemovesEverything() {
        var searches = RecentSearches(storage: "One\nTwo")
        searches.clear()

        XCTAssertEqual(searches.queries, [])
        XCTAssertEqual(searches.storage, "")
    }

    func testNewlinesBecomeSpacesAndBlankQueriesAreIgnored() {
        var searches = RecentSearches(storage: "")
        searches.add("  hard\nfork  ")
        searches.add(" \n ")

        XCTAssertEqual(searches.queries, ["hard fork"])
        XCTAssertEqual(RecentSearches(storage: searches.storage), searches)
    }
}

@MainActor
final class DiscoverySearchStateTests: XCTestCase {
    private func makeViewModel(
        _ response: @escaping @Sendable (URLRequest) -> LibraryStubURLProtocol.Response
    ) -> DiscoveryViewModel {
        LibraryStubURLProtocol.handler = response
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        return DiscoveryViewModel(directory: PodcastDirectory(session: URLSession(configuration: configuration)))
    }

    func testEmptyResultRecordsTheCompletedQuery() async {
        let viewModel = makeViewModel { _ in .ok(Data(#"{"resultCount":0,"results":[]}"#.utf8)) }
        defer { LibraryStubURLProtocol.handler = nil }
        viewModel.searchText = "  qzxqv "

        await viewModel.searchPodcasts()

        XCTAssertEqual(viewModel.lastCompletedQuery, "qzxqv")
        XCTAssertEqual(viewModel.searchResults.count, 0)
        XCTAssertNil(viewModel.searchErrorMessage)
        XCTAssertFalse(viewModel.isSearching)
    }

    func testFailedSearchSetsItsOwnErrorAndLeavesTheChartErrorAlone() async {
        let viewModel = makeViewModel { _ in .httpError(statusCode: 500) }
        defer { LibraryStubURLProtocol.handler = nil }
        viewModel.errorMessage = "Charts failed"
        viewModel.searchText = "planet money"

        await viewModel.searchPodcasts()
        XCTAssertEqual(viewModel.lastCompletedQuery, "planet money")
        XCTAssertNotNil(viewModel.searchErrorMessage)

        viewModel.searchText = ""
        await viewModel.searchPodcasts()
        XCTAssertNil(viewModel.searchErrorMessage)
        XCTAssertEqual(viewModel.errorMessage, "Charts failed")
    }
}

/// The launch prefetch and the Discover tab share one chart load.
@MainActor
final class DiscoverChartLoadTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        func increment() { lock.lock(); count += 1; lock.unlock() }
    }

    private nonisolated static let chart = #"""
    {"feed":{"entry":[{"im:name":{"label":"Show"},"im:artist":{"label":"Author"},"im:image":[],
    "id":{"attributes":{"im:id":"7"}}}]}}
    """#
    private nonisolated static let lookup = #"""
    {"results":[{"collectionId":7,"artistName":"Author","collectionName":"Show",
    "feedUrl":"https://example.com/7.xml","trackCount":1,"primaryGenreName":"News"}]}
    """#

    func testDiscoverJoinsTheLaunchLoadInsteadOfFetchingAgain() async {
        let chartRequests = Counter()
        LibraryStubURLProtocol.handler = { request in
            guard request.url?.absoluteString.contains("toppodcasts") == true else {
                return .ok(Data(Self.lookup.utf8))
            }
            chartRequests.increment()
            return .ok(Data(Self.chart.utf8))
        }
        defer { LibraryStubURLProtocol.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let viewModel = DiscoveryViewModel(
            directory: PodcastDirectory(session: URLSession(configuration: configuration)), chartsCacheURL: nil
        )

        async let launch: Void = viewModel.loadDataIfNeeded()
        async let discover: Void = viewModel.loadDataIfNeeded()
        _ = await (launch, discover)
        await viewModel.loadDataIfNeeded()

        XCTAssertEqual(chartRequests.value, 1)
        XCTAssertEqual(viewModel.charts.map(\.id), [7])
        XCTAssertEqual(viewModel.chartRanks, [7: 1])
    }
}
