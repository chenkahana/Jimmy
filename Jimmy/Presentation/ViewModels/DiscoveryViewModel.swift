import Foundation
import Combine
import os
import JimmyKit
import Network
import SwiftUI

/// Thrown by `DiscoveryViewModel.withTimeout(seconds:operation:)` when `operation` doesn't finish
/// in time. Previously defined on the now-deleted `BackgroundRefreshService` (an unrelated type
/// that happened to also declare one); this is its only remaining caller.
private struct TimeoutError: Error {}

/// ViewModel for Discovery functionality following MVVM patterns
@MainActor
class DiscoveryViewModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "DiscoveryViewModel")
    static let shared = DiscoveryViewModel(directory: PodcastDirectory())
    // MARK: - Published Properties
    @Published var searchText: String = ""
    /// Starts true: Discover loads the chart as soon as it appears, so its first frame shows placeholders, not
    /// the error.
    @Published var isLoading: Bool = true
    @Published var isSearching: Bool = false
    @Published var searchResults: [PodcastSearchResult] = []
    /// The trimmed query whose results `searchResults` holds, set once a search finishes. "No Results" is
    /// only true for this query, never for text that hasn't been searched yet.
    @Published private(set) var lastCompletedQuery: String?
    /// Why the last search failed, if it did. Kept apart from `errorMessage`, which is about the charts.
    @Published private(set) var searchErrorMessage: String?
    /// Apple's top podcasts chart, in rank order.
    @Published var charts: [PodcastSearchResult] = []
    /// Each chart show's rank, from the chart list `charts` was looked up from. Empty for a chart read from
    /// the cache, whose order is its rank.
    @Published private(set) var chartRanks: [Int: Int] = [:]
    /// True while `charts` holds only the shows looked up so far, so its top shows aren't the chart's yet.
    @Published private(set) var isChartPartial = false
    /// Artwork colors sampled by `prefetch()`, so the hero opens on its color instead of fading into it.
    @Published private(set) var artworkColors: [URL: Color] = [:]
    /// Why the charts failed to load, if they did.
    @Published var errorMessage: String?
    /// Why the last subscribe failed; non-nil presents the failure alert.
    @Published var subscribeFailure: String?
    /// Feed URLs with a subscribe in flight, for `isProcessing(_:)`.
    @Published private(set) var processingFeedURLs: Set<URL> = []

    var hasAnyData: Bool { !charts.isEmpty }

    // MARK: - Private Properties
    /// Apple Podcasts search and charts (JimmyKit). Injectable so tests can stub it instead of
    /// hitting the network.
    private let directory: PodcastDirectory
    /// The last chart that loaded, kept on device so Top Shows has something to show when a fetch fails.
    private let chartsCacheURL: URL?
    /// True once the chart has loaded this launch; a chart read from the cache still gets refreshed.
    private var hasLoadedCharts = false
    /// The chart load under way, which a second caller waits on instead of fetching again.
    private var chartsLoad: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var searchTask: Task<Void, Never>?

    static let defaultChartsCacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("top-shows.json")

    // MARK: - Initialization
    init(directory: PodcastDirectory, chartsCacheURL: URL? = DiscoveryViewModel.defaultChartsCacheURL) {
        self.directory = directory
        self.chartsCacheURL = chartsCacheURL
        if let chartsCacheURL, let data = try? Data(contentsOf: chartsCacheURL),
           let cached = try? JSONDecoder().decode([PodcastSearchResult].self, from: data) {
            charts = cached
        }
        setupSearchBinding()
    }

    deinit {
        searchTask?.cancel()
    }

    // MARK: - Private Methods
    private func setupSearchBinding() {
        $searchText
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.searchTask?.cancel()
                self?.searchTask = Task { [weak self] in
                    await self?.searchPodcasts()
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Public Methods
    func refreshData() async {
        isLoading = true
        errorMessage = nil

        do {
            // The chart list is one small request; its shows are then looked up in parallel chunks,
            // each painted as it lands. Each request has its own 8 s limit and one retry, so there is
            // no single all-or-nothing timer.
            let entries = try await directory.topChartEntries(limit: 50)
            let rank = Dictionary(entries.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            let lookedUp = try await directory.lookup(ids: entries.map(\.id)) { [weak self] partial in
                await MainActor.run {
                    // Paint early only when there is nothing from the cache on screen yet.
                    guard let self, self.charts.isEmpty else { return }
                    self.chartRanks = rank
                    self.isChartPartial = true
                    self.charts = partial.sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
                        .map(Self.podcastSearchResult(from:))
                }
            }

            // The lookup doesn't promise the chart's order; put the shows back in rank order.
            let resultsByID = Dictionary(lookedUp.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            chartRanks = rank
            charts = entries.compactMap { resultsByID[$0.id] }.map(Self.podcastSearchResult(from:))
            isChartPartial = false
            hasLoadedCharts = true
            if let chartsCacheURL, let data = try? JSONEncoder().encode(charts) {
                try? data.write(to: chartsCacheURL, options: .atomic)
            }
        } catch {
            errorMessage = error.localizedDescription
            Self.logger.error("DiscoveryViewModel: Failed to refresh data - \(error.localizedDescription)")
        }

        isLoading = false
    }

    func loadDataIfNeeded() async {
        // Once per launch; a failed load tries again next time Discover appears. A load already under way,
        // such as the launch prefetch, is joined rather than started again.
        guard !hasLoadedCharts else { return }
        if let chartsLoad { return await chartsLoad.value }

        let load = Task { await refreshData() }
        chartsLoad = load
        await load.value
        chartsLoad = nil
    }

    /// Loads Discover at launch, so the tab opens ready: the chart, then the artwork and colors of the
    /// shows the hero is likely to open on. Skipped in Low Data Mode, and artwork waits for a network
    /// that isn't metered; opening Discover still loads the chart either way.
    func prefetch() async {
        let path = await Self.currentPath()
        guard !path.isConstrained else { return }
        await loadDataIfNeeded()
        guard !path.isExpensive else { return }

        let urls = charts.prefix(DiscoverLanding.featureLimit * 2).compactMap(\.artworkURL)
        await withTaskGroup(of: (URL, Color?).self) { group in
            for url in urls {
                group.addTask {
                    _ = await BulletproofImageCache.shared.loadImage(from: url)
                    return (url, await ArtworkColorExtractor.dominantColor(of: url))
                }
            }
            for await (url, color) in group {
                artworkColors[url] = color
            }
        }
    }

    /// The network path right now, from a one-off check.
    private nonisolated static func currentPath() async -> (isConstrained: Bool, isExpensive: Bool) {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                // The handler runs on the monitor's serial queue; clearing it makes the first update the only one.
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: (path.isConstrained, path.isExpensive))
            }
            monitor.start(queue: DispatchQueue(label: "com.chenkahana.Jimmy.discover-prefetch"))
        }
    }

    func searchPodcasts() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !query.isEmpty else {
            searchResults = []
            isSearching = false
            searchErrorMessage = nil
            lastCompletedQuery = query
            return
        }

        let latencyToken = InteractionLatencyTracker.shared.begin(.discoverSearch, detail: query)
        isSearching = true

        let outcome: Result<[PodcastSearchResult], Error>
        do {
            outcome = .success(try await directory.search(query: query).map(Self.podcastSearchResult(from:)))
        } catch {
            outcome = .failure(error)
        }

        // A newer query has taken over; its own search sets the state.
        guard !Task.isCancelled, query == searchText.trimmingCharacters(in: .whitespacesAndNewlines) else {
            InteractionLatencyTracker.shared.end(latencyToken)
            return
        }

        switch outcome {
        case .success(let results):
            searchResults = results
            searchErrorMessage = nil
        case .failure(let error):
            searchResults = []
            searchErrorMessage = error.localizedDescription
            Self.logger.error("DiscoveryViewModel: Search failed - \(error.localizedDescription)")
        }
        lastCompletedQuery = query
        isSearching = false
        Task {
            await DiscoverSearchTip.searchedCatalog.donate()
        }
        InteractionLatencyTracker.shared.end(latencyToken)
    }

    /// Feed URLs of every subscribed show, for checking many rows against one set.
    func subscribedFeedURLs() -> Set<URL> {
        Set(AppModel.current?.podcasts.map(\.feedURL) ?? [])
    }

    /// `FeedURLNormalizer` keys of every subscribed show, so `http`/`https` and trailing-slash variants match.
    func followedFeedKeys() -> Set<String> {
        Set(AppModel.current?.podcasts.map { FeedURLNormalizer.key(for: $0.feedURL) } ?? [])
    }

    /// True once the library's first snapshot has arrived, so an empty `followedFeedKeys()` means no follows.
    var hasLoadedFollows: Bool { AppModel.current?.hasLoadedPodcasts ?? false }

    func isProcessing(_ result: PodcastSearchResult) -> Bool {
        processingFeedURLs.contains(result.feedURL)
    }

    func subscribe(to result: PodcastSearchResult) async {
        guard !processingFeedURLs.contains(result.feedURL) else { return }
        processingFeedURLs.insert(result.feedURL)
        defer { processingFeedURLs.remove(result.feedURL) }
        do {
            guard try await AppModel.current?.subscribe(feedURL: result.feedURL) != nil else {
                throw AppModelError.storeNotReady
            }
            Self.logger.info("DiscoveryViewModel: Successfully subscribed to \(result.title)")
        } catch {
            subscribeFailure = error.localizedDescription
            Self.logger.error("DiscoveryViewModel: Unexpected error subscribing to \(result.title): \(error)")
        }
    }

    // MARK: - Utility Functions

    /// Converts a `JimmyKit.PodcastDirectoryResult` into the app's own `PodcastSearchResult`,
    /// so screens and views keep the type they already render.
    private static func podcastSearchResult(from result: PodcastDirectoryResult) -> PodcastSearchResult {
        PodcastSearchResult(
            id: result.id,
            title: result.title,
            author: result.author,
            feedURL: result.feedURL,
            artworkURL: result.artworkURL,
            description: result.description,
            genre: result.genre,
            trackCount: result.trackCount
        )
    }

    /// Add timeout to async operations to prevent hanging
    private func withTimeout<T: Sendable>(seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }

            guard let result = try await group.next() else {
                throw TimeoutError()
            }

            group.cancelAll()
            return result
        }
    }
}
