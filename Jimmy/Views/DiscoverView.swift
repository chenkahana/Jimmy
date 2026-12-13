import JimmyKit
import Network
import SwiftUI

struct DiscoverView: View {
    @StateObject private var viewModel = DiscoveryViewModel.shared
    @Environment(ShellStore.self) private var shell
    @FocusState private var isSearchFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(AppModel.self) private var appModel
    @AppStorage(PrivateHPRPreview.optInKey) private var privatePreviewOptIn = false
    @State private var privatePreviewOnline = false
    @State private var privatePreviewLoading = false
    @State private var privatePreviewMediaInvalid = false
    @State private var privatePreviewError: String?
    @Namespace private var discoverNamespace
    @State private var selectedDestination: DiscoverNavigationDestination?
    @State private var selectedCatalog: DiscoverCatalogDestination?
    @State private var detailOpenToken: InteractionLatencyTracker.Token?
    /// `RecentSearches.storage`: the last few submitted queries, newest first, one per line.
    @AppStorage("discoverRecentSearches") private var recentSearchesStorage = ""

    private var query: String {
        shell.discoverSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        content
            .navigationTitle("Discover")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { ShellMenu() }
            }
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: Binding(
                    get: { shell.discoverSearchQuery },
                    set: { newValue in
                        shell.updateDiscoverSearch(query: newValue)
                        viewModel.searchText = newValue
                    }
                ),
                isPresented: Binding(
                    get: { shell.isDiscoverSearchFocused },
                    set: { newValue in
                        shell.setDiscoverSearchFocused(newValue)
                        isSearchFieldFocused = newValue
                    }
                ),
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Shows"
            )
            .onSubmit(of: .search) {
                rememberSearch(query)
            }
            .focused($isSearchFieldFocused)
            .onChange(of: shell.discoverSearchQuery) { _, newQuery in
                if viewModel.searchText != newQuery {
                    viewModel.searchText = newQuery
                }
            }
            .onChange(of: shell.isDiscoverSearchFocused) { _, newValue in
                isSearchFieldFocused = newValue
            }
            .onAppear {
                if viewModel.searchText != shell.discoverSearchQuery {
                    viewModel.searchText = shell.discoverSearchQuery
                }
            }
            .task {
                await viewModel.loadDataIfNeeded()
            }
            .task(id: locale.identifier) {
                await observePrivatePreviewConnectivity()
            }
            .onChange(of: privatePreviewOptIn) { _, optedIn in
                if !optedIn {
                    privatePreviewError = nil
                    Task { await appModel.closePrivateHPRPreview() }
                }
            }
            // The checkmark confirms a subscribe; only a failure interrupts.
            .alert("Couldn’t Follow", isPresented: Binding(
                get: { viewModel.subscribeFailure != nil },
                set: { if !$0 { viewModel.subscribeFailure = nil } }
            )) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(viewModel.subscribeFailure ?? "")
            }
            .navigationDestination(item: $selectedDestination, destination: showDetail)
            .navigationDestination(item: $selectedCatalog) { destination in
                switch destination {
                case .popular:
                    catalogPage(title: "Popular", shows: viewModel.charts, source: "popular")
                case .topic(let topic):
                    catalogPage(title: topic, shows: shows(in: topic), source: "topic-\(topic)")
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !query.isEmpty {
            searchResults
        } else {
            landing
        }
    }

    // MARK: - Landing

    private var languageCode: String { locale.language.languageCode?.identifier ?? "" }

    private func observePrivatePreviewConnectivity() async {
        privatePreviewOnline = false
        guard PrivateHPRPreview.mayOffer(
            buildEnabled: PrivateHPRPreview.buildEnabled, language: languageCode, now: .now
        ) else { return }
        for await online in DiscoverRecommendationConnectivity.updates() {
            guard !Task.isCancelled else { break }
            privatePreviewOnline = online
        }
    }

    @ViewBuilder
    private var privatePreviewSection: some View {
        if PrivateHPRPreview.mayOffer(buildEnabled: PrivateHPRPreview.buildEnabled, language: languageCode, now: .now) {
            Section("Private Discover preview") {
                Toggle("TTS and open-source licensing", isOn: $privatePreviewOptIn)
                if let privatePreviewError, privatePreviewOptIn {
                    Text(privatePreviewError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !privatePreviewMediaInvalid,
                   let card = PrivateHPRPreview.section(
                       buildEnabled: PrivateHPRPreview.buildEnabled, optedIn: privatePreviewOptIn,
                       online: privatePreviewOnline, language: languageCode, now: .now
                   )?.cards.first {
                    DiscoverEpisodeFeatureCard(episode: card, isLoading: privatePreviewLoading) {
                        Task { await startPrivatePreview(card) }
                    }
                    .listRowSeparator(.hidden)
                }
            }
        }
    }

    private func startPrivatePreview(_ card: DiscoverRecommendationAdapter.Card) async {
        guard privatePreviewOptIn, !privatePreviewLoading else { return }
        privatePreviewLoading = true
        privatePreviewError = nil
        defer { privatePreviewLoading = false }
        do {
            try await appModel.openPrivateHPRPreview(card, startPlaying: true)
        } catch let error as PrivateHPRPreview.MediaError {
            switch error {
            case .changedMedia, .invalidResponse:
                privatePreviewMediaInvalid = true
                privatePreviewError = "This episode is hidden because the publisher’s audio could not be verified."
            case .noVerifiedCopy:
                privatePreviewError = "Couldn’t load this episode. Check your connection and try again."
            }
        } catch {
            privatePreviewError = "Couldn’t load this episode. Check your connection and try again."
        }
    }

    private var topics: [String] {
        Array(Set(viewModel.charts.map(\.genre).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func shows(in topic: String) -> [PodcastSearchResult] {
        viewModel.charts.filter { $0.genre == topic }
    }

    private var landing: some View {
        List {
            privatePreviewSection

            if !topics.isEmpty {
                Section {
                    DiscoverTopicGrid(topics: topics) { topic in
                        selectedCatalog = .topic(topic)
                    }
                    .listRowSeparator(.hidden)
                } header: {
                    Text("Browse Topics")
                }
            }

            Section {
                if viewModel.charts.isEmpty {
                    popularUnavailable
                        .listRowSeparator(.hidden)
                } else {
                    if viewModel.errorMessage != nil && !viewModel.isLoading {
                        Label("Showing available chart results", systemImage: "clock.arrow.circlepath")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    chartRows(
                        Array(viewModel.charts.prefix(3)), source: "landing",
                        showRank: !viewModel.isLoading, onOpen: openPodcast
                    )
                    if viewModel.charts.count > 3 {
                        Button("See All Popular Shows") { selectedCatalog = .popular }
                            .frame(minHeight: JimmyDesign.minHit, alignment: .leading)
                    }
                    if viewModel.errorMessage != nil && !viewModel.isLoading {
                        retryPopular
                    }
                }
            } header: {
                Text("Popular")
            } footer: {
                Text("From Apple Podcasts charts")
            }

            if !recentSearches.queries.isEmpty {
                Section {
                    ForEach(recentSearches.queries, id: \.self) { recent in
                        Button(recent) { runSearch(recent) }
                            .foregroundStyle(.primary)
                    }
                    .onDelete { offsets in
                        updateRecentSearches { $0.remove(atOffsets: offsets) }
                    }
                } header: {
                    recentSearchesHeader
                }
            }
        }
        .listStyle(.plain)
        .headerProminence(.increased)
        .refreshable { await viewModel.refreshData() }
    }

    @ViewBuilder
    private var popularUnavailable: some View {
        if viewModel.isLoading {
            ProgressView("Loading popular shows")
        } else if viewModel.errorMessage != nil {
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.sm) {
                Label("Couldn’t load popular shows", systemImage: "wifi.exclamationmark")
                    .font(.headline)
                Text("Check your connection and try again. Downloaded episodes are still in Library.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                retryPopular
            }
            .padding(.vertical, JimmyDesign.Spacing.sm)
        } else {
            Text("No popular shows are available right now.")
                .foregroundStyle(.secondary)
        }
    }

    private var retryPopular: some View {
        Button("Try Again") { Task { await viewModel.refreshData() } }
            .frame(minHeight: JimmyDesign.minHit, alignment: .leading)
    }

    private func catalogPage(title: String, shows: [PodcastSearchResult], source: String) -> some View {
        DiscoverCatalogPage(title: title, isEmpty: shows.isEmpty) { selection in
            chartRows(shows, source: source, showRank: source == "popular" && !viewModel.isLoading) { result, sourceID in
                selection.wrappedValue = prepareShowDetail(result, sourceID: sourceID)
            }
        } detail: { destination in
            showDetail(destination)
        }
    }

    private func chartRows(
        _ shows: [PodcastSearchResult], source: String, showRank: Bool,
        onOpen: @escaping (PodcastSearchResult, String) -> Void
    ) -> some View {
        let subscribedFeedURLs = viewModel.subscribedFeedURLs()
        return ForEach(Array(shows.enumerated()), id: \.element.id) { index, result in
            let sourceID = "discover-\(source)-\(result.id)"
            DiscoverTopShowRow(
                index: showRank ? index + 1 : nil,
                result: result,
                isSubscribed: subscribedFeedURLs.contains(result.feedURL),
                isProcessing: viewModel.isProcessing(result),
                onOpen: { onOpen(result, sourceID) },
                onSubscribe: { Task { await viewModel.subscribe(to: result) } }
            )
            .matchedTransitionSource(id: sourceID, in: discoverNamespace)
        }
    }

    private var recentSearchesHeader: some View {
        let clear = Button("Clear") {
            updateRecentSearches { $0.clear() }
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel("Clear Recent Searches")

        // Side by side when it fits; at large text sizes Clear moves under the title instead of truncating it.
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text("Recent Searches")
                Spacer()
                clear
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Recent Searches")
                clear
            }
        }
    }

    // MARK: - Search Results

    @ViewBuilder
    private var searchResults: some View {
        let hasFinished = !viewModel.isSearching && viewModel.lastCompletedQuery == query
        let subscribedFeedURLs = viewModel.subscribedFeedURLs()
        if hasFinished, viewModel.searchErrorMessage != nil {
            ContentUnavailableView {
                Label("Couldn’t Search", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try Again") {
                    Task { await viewModel.searchPodcasts() }
                }
                .buttonStyle(.glassProminent)
            }
        } else if hasFinished, viewModel.searchResults.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                if viewModel.searchResults.isEmpty || viewModel.lastCompletedQuery != query {
                    ProgressView("Searching")
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(viewModel.searchResults) { result in
                        let sourceID = "discover-search-\(result.id)"
                        DiscoverSearchResultRow(
                            result: result,
                            isSubscribed: subscribedFeedURLs.contains(result.feedURL),
                            isProcessing: viewModel.isProcessing(result),
                            onOpen: {
                                rememberSearch(query)
                                openPodcast(result, sourceID: sourceID)
                            },
                            onSubscribe: { Task { await viewModel.subscribe(to: result) } }
                        )
                        .matchedTransitionSource(id: sourceID, in: discoverNamespace)
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

#Preview {
    NavigationStack {
        DiscoverView()
    }
    .environment(ShellStore.shared)
}

// MARK: - Recent Searches

extension DiscoverView {
    private var recentSearches: RecentSearches {
        RecentSearches(storage: recentSearchesStorage)
    }

    private func updateRecentSearches(_ change: (inout RecentSearches) -> Void) {
        var searches = recentSearches
        change(&searches)
        recentSearchesStorage = searches.storage
    }

    private func rememberSearch(_ query: String) {
        updateRecentSearches { $0.add(query) }
    }

    private func runSearch(_ query: String) {
        shell.updateDiscoverSearch(query: query)
        viewModel.searchText = query
        rememberSearch(query)
    }
}

// MARK: - Navigation

extension DiscoverView {
    private func openPodcast(_ result: PodcastSearchResult, sourceID: String) {
        selectedDestination = prepareShowDetail(result, sourceID: sourceID)
    }

    private func prepareShowDetail(_ result: PodcastSearchResult, sourceID: String) -> DiscoverNavigationDestination {
        detailOpenToken = InteractionLatencyTracker.shared.begin(.podcastDetailOpen, detail: result.title)
        return .podcast(result: result, sourceID: sourceID)
    }

    @ViewBuilder
    private func showDetail(_ destination: DiscoverNavigationDestination) -> some View {
        switch destination {
        case .podcast(let result, let sourceID):
            let detail = AsyncPodcastDetailView(searchResult: result)
                .task { finishDetailOpenMeasurement() }
            if reduceMotion {
                detail
            } else {
                detail.navigationTransition(.zoom(sourceID: sourceID, in: discoverNamespace))
            }
        }
    }

    private func finishDetailOpenMeasurement() {
        guard let detailOpenToken else {
            return
        }

        InteractionLatencyTracker.shared.end(detailOpenToken)
        self.detailOpenToken = nil
    }
}

/// Catalog show pushes belong to the visible catalog page, not to Discover's
/// root show binding. Native Back therefore pops the show before the catalog.
private struct DiscoverCatalogPage<Rows: View, Detail: View>: View {
    let title: String
    let isEmpty: Bool
    let rows: (Binding<DiscoverNavigationDestination?>) -> Rows
    let detail: (DiscoverNavigationDestination) -> Detail
    @State private var selectedShow: DiscoverNavigationDestination?

    var body: some View {
        List {
            if isEmpty {
                Text("No shows are available right now.")
                    .foregroundStyle(.secondary)
            } else {
                rows($selectedShow)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selectedShow, destination: detail)
    }
}

private enum DiscoverNavigationDestination: Identifiable, Hashable {
    case podcast(result: PodcastSearchResult, sourceID: String)

    var id: String {
        switch self {
        case .podcast(let result, let sourceID):
            return "podcast-\(result.id)-\(sourceID)"
        }
    }

    static func == (lhs: DiscoverNavigationDestination, rhs: DiscoverNavigationDestination) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

private enum DiscoverCatalogDestination: Hashable {
    case popular
    case topic(String)
}


private nonisolated enum DiscoverRecommendationConnectivity {
    static func updates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            // Read the OS path state; do not probe a feed, audio URL or external service.
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "Jimmy.DiscoverRecommendationConnectivity"))
        }
    }
}
