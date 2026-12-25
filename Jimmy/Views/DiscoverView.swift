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
    /// Verifying or downloading the preview; cancelled on leaving Discover or opting out, so it
    /// can't start audio later. Playback it already installed carries on.
    @State private var privatePreviewTask: Task<Void, Never>?
    @Namespace private var discoverNamespace
    @State private var selectedDestination: DiscoverNavigationDestination?
    @State private var selectedCatalog: DiscoverCatalogDestination?
    @State private var detailOpenToken: InteractionLatencyTracker.Token?
    /// The Top Charts topic filter; nil is All. Kept while the listener opens shows and comes back.
    @State private var selectedTopic: String?
    @State private var editorialSection: DiscoverRecommendationAdapter.Section?
    @State private var editorialDestination: DiscoverEpisodeRanker.EpisodeID?
    @State private var editorialExpiry: Task<Void, Never>?
    @State private var editorialRequest: Task<Void, Never>?
    @State private var loadingEditorialAudio = false
    @State private var editorialPlayFailed = false
    @State private var editorialMediaRejected: Set<DiscoverEpisodeRanker.EpisodeID> = []
    /// `RecentSearches.storage`: the last few submitted queries, newest first, one per line.
    @AppStorage("discoverRecentSearches") private var recentSearchesStorage = ""

    private var query: String {
        shell.discoverSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        content
            .jimmyThemeCanvas(scrolls: true)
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
            .task(id: locale.identifier) { await observeEditorialAvailability() }
            .onDisappear {
                privatePreviewTask?.cancel()
                editorialRequest?.cancel()
            }
            .onChange(of: query.isEmpty) { _, isLanding in
                if !isLanding { editorialRequest?.cancel() }
            }
            .onChange(of: privatePreviewOptIn) { _, optedIn in
                if !optedIn {
                    privatePreviewTask?.cancel()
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
            .alert("Couldn’t Play Episode", isPresented: $editorialPlayFailed) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("The approved audio could not be verified or loaded. If the episode is still shown, try Play again.")
            }
            .navigationDestination(item: $editorialDestination, destination: editorialDetail)
            .navigationDestination(item: $selectedDestination, destination: showDetail)
            .navigationDestination(item: $selectedCatalog) { destination in
                switch destination {
                case .popular:
                    catalogPage(title: String(localized: "Top Charts"), shows: landingModel.chart(topic: nil), source: "popular")
                case .topic(let topic):
                    catalogPage(title: DiscoverTopic.title(topic), shows: landingModel.chart(topic: topic), source: "topic-\(topic)")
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
                        .font(.jimmy(.footnote))
                        .foregroundStyle(.secondary)
                }
                if !privatePreviewMediaInvalid,
                   let card = PrivateHPRPreview.section(
                       buildEnabled: PrivateHPRPreview.buildEnabled, optedIn: privatePreviewOptIn,
                       online: privatePreviewOnline, language: languageCode, now: .now
                   )?.cards.first {
                    PrivateHPRPreviewCard(episode: card, isLoading: privatePreviewLoading) {
                        startPrivatePreview(card)
                    }
                    .listRowSeparator(.hidden)
                }
            }
        }
    }

    private func startPrivatePreview(_ card: DiscoverRecommendationAdapter.Card) {
        guard privatePreviewOptIn, !privatePreviewLoading else { return }
        privatePreviewLoading = true
        privatePreviewError = nil
        privatePreviewTask = Task {
            defer { privatePreviewLoading = false }
            do {
                try await appModel.openPrivateHPRPreview(card, startPlaying: true)
            } catch where Task.isCancelled {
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
    }

    private func observeEditorialAvailability() async {
        editorialSection = nil
        editorialExpiry?.cancel()
        defer { editorialExpiry?.cancel() }
        guard let snapshot = DiscoverEditorialRoute.productionSnapshot() else { return }
        let language = languageCode
        for await online in DiscoverRecommendationConnectivity.updates() {
            guard !Task.isCancelled else { break }
            let section = DiscoverEditorialRoute.offer(
                from: snapshot, online: online, language: language, now: .now,
                playbackVerified: DiscoverEditorialRoute.productionPlaybackVerified
            )
            editorialSection = section
            editorialExpiry?.cancel()
            if let deadline = section?.validUntil {
                editorialExpiry = Task {
                    // Stay current even if the listener leaves the app open in episode details.
                    let waiting = max(0, deadline.timeIntervalSinceNow)
                    try? await Task.sleep(for: .seconds(waiting))
                    if !Task.isCancelled, editorialSection?.validUntil == deadline { editorialSection = nil }
                }
            }
        }
    }

    private var unexpiredEditorialSection: DiscoverRecommendationAdapter.Section? {
        guard let editorialSection, Date.now < editorialSection.validUntil else { return nil }
        let result = editorialSection.excludingCards(withIDs: editorialMediaRejected)
        return result.cards.isEmpty ? nil : result
    }

    private func currentEditorialCard(_ id: DiscoverEpisodeRanker.EpisodeID) -> DiscoverRecommendationAdapter.Card? {
        unexpiredEditorialSection?.cards.first(where: { $0.id == id })
    }

    @ViewBuilder
    private func editorialDetail(_ id: DiscoverEpisodeRanker.EpisodeID) -> some View {
        if let card = currentEditorialCard(id) {
            DiscoverEditorialEpisodeDetail(card: card, isLoading: loadingEditorialAudio) { startEditorialPlayback(id) }
                .onDisappear { editorialRequest?.cancel() }
        } else {
            ContentUnavailableView("Episode Unavailable", systemImage: "waveform.slash")
        }
    }

    private func editorialActions(for id: DiscoverEpisodeRanker.EpisodeID) -> DiscoverFeaturedEpisodes.Actions? {
        guard let card = currentEditorialCard(id) else { return nil }
        return .init(
            open: { if currentEditorialCard(id) != nil { editorialDestination = id } },
            play: { startEditorialPlayback(id) },
            follow: {
                guard let current = currentEditorialCard(id), current == card else { return }
                Task { await viewModel.subscribe(feedURL: current.canonicalFeed, title: current.show) }
            },
            isLoadingAudio: loadingEditorialAudio,
            isFollowing: viewModel.followedFeedKeys().contains(id.feed),
            isUpdatingFollow: viewModel.isProcessing(feedURL: card.canonicalFeed)
        )
    }

    private func startEditorialPlayback(_ id: DiscoverEpisodeRanker.EpisodeID) {
        guard !loadingEditorialAudio, let card = currentEditorialCard(id) else { return }
        loadingEditorialAudio = true
        editorialRequest = Task {
            defer { loadingEditorialAudio = false }
            do {
                try await appModel.playDiscoverEditorial(card) { currentEditorialCard(id) == card }
            } catch {
                guard !Task.isCancelled, currentEditorialCard(id) == card else { return }
                if let rejected = error as? DiscoverEditorialRoute.VerificationError {
                    switch rejected {
                    case .changedIdentity, .changedMedia: editorialMediaRejected.insert(id)
                    case .ineligible, .unexpectedResponse: break
                    }
                }
                editorialPlayFailed = true
            }
        }
    }

    private var landingModel: DiscoverLanding {
        DiscoverLanding(
            charts: viewModel.charts, chartRanks: viewModel.chartRanks, followedFeedKeys: viewModel.followedFeedKeys(),
            excludedShelfFeedKeys: Set(unexpiredEditorialSection?.cards.map(\.id.feed) ?? [])
        )
    }

    /// How many chart rows the landing page shows before See All.
    private static let chartPreviewCount = 10

    private var landing: some View {
        let model = landingModel
        let followed = viewModel.followedFeedKeys()
        return List {
            privatePreviewSection

            if let section = unexpiredEditorialSection {
                DiscoverFeaturedEpisodes(section: section, actionsForEpisode: editorialActions)
                    .padding(.horizontal, DiscoverLayout.margin)
                    .landingRow()
            }

            ForEach(model.shelves) { shelf in
                shelfView(shelf)
                    .padding(.top, DiscoverLayout.sectionGap - JimmyDesign.Spacing.md)
                    .landingRow()
            }

            chartsSection(model, followed: followed)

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
                    .font(.jimmy(.headline))
                Text("Check your connection and try again. Downloaded episodes are still in Library.")
                    .font(.jimmy(.footnote))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                retryPopular
            }
            .padding(.vertical, JimmyDesign.Spacing.sm)
        } else {
            Text("No popular shows are available right now.")
                .foregroundStyle(JimmyDesign.Palette.mutedText)
        }
    }

    private var retryPopular: some View {
        Button("Try Again") { Task { await viewModel.refreshData() } }
            .frame(minHeight: JimmyDesign.minHit, alignment: .leading)
    }

    private func catalogPage(title: String, shows: [DiscoverLanding.RankedShow], source: String) -> some View {
        DiscoverCatalogPage(title: title, isEmpty: shows.isEmpty) { selection in
            chartRows(shows, source: source, showRank: !viewModel.isLoading) { result, sourceID in
                selection.wrappedValue = prepareShowDetail(result, sourceID: sourceID)
            }
        } detail: { destination in
            showDetail(destination)
        }
    }

    private func chartRows(
        _ shows: [DiscoverLanding.RankedShow], source: String, showRank: Bool,
        onOpen: @escaping (PodcastSearchResult, String) -> Void
    ) -> some View {
        let followed = viewModel.followedFeedKeys()
        return ForEach(shows) { entry in
            let result = entry.show
            let sourceID = "discover-\(source)-\(result.id)"
            DiscoverTopShowRow(
                index: showRank ? entry.rank : nil,
                result: result,
                isSubscribed: followed.contains(FeedURLNormalizer.key(for: result.feedURL)),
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
        .font(.jimmy(.body))
        .foregroundStyle(JimmyDesign.Palette.mutedText)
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
        let followed = viewModel.followedFeedKeys()
        if hasFinished, viewModel.searchErrorMessage != nil {
            ContentUnavailableView {
                JimmyEmptyStateLabel(title: Text("Couldn’t Search"), systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
                    .font(.jimmy(.subheadline))
            } actions: {
                Button("Try Again") {
                    Task { await viewModel.searchPodcasts() }
                }
                .buttonStyle(.glassProminent)
                .jimmyProminentTint()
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
                            isSubscribed: followed.contains(FeedURLNormalizer.key(for: result.feedURL)),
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

// MARK: - Landing Modules

extension DiscoverView {
    @ViewBuilder
    private func shelfView(_ shelf: DiscoverLanding.Shelf) -> some View {
        let source = "discover-shelf-\(shelf.shows.first?.id ?? 0)"
        switch shelf.kind {
        case .becauseYouFollow(let showTitle, let topic):
            DiscoverShelf(
                title: String(localized: "Because You Follow \(showTitle)"),
                subtitle: String(localized: "More \(DiscoverTopic.title(topic)) from the charts"),
                shows: shelf.shows, detail: { $0.show.author },
                sourceID: { "\(source)-\($0.id)" }, namespace: discoverNamespace,
                onOpen: { openPodcast($0.show, sourceID: "\(source)-\($0.id)") }
            )
        case .topOfEachTopic:
            DiscoverShelf(
                title: String(localized: "Top Show in Each Topic"),
                subtitle: nil,
                shows: shelf.shows, detail: { DiscoverTopic.title($0.show.genre) },
                sourceID: { "\(source)-\($0.id)" }, namespace: discoverNamespace,
                onOpen: { openPodcast($0.show, sourceID: "\(source)-\($0.id)") }
            )
        }
    }

    /// Apple's chart, with ranks from the whole chart even when one topic is showing.
    @ViewBuilder
    private func chartsSection(_ model: DiscoverLanding, followed: Set<String>) -> some View {
        let topic = selectedTopic.flatMap { model.topics.contains($0) ? $0 : nil }
        let shows = model.chart(topic: topic)
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.md) {
            DiscoverSectionTitle(
                title: String(localized: "Top Charts"),
                subtitle: topic.map { String(localized: "\(DiscoverTopic.title($0)) · ranked among all Apple Podcasts shows") }
                    ?? String(localized: "Apple Podcasts · United States")
            )
            .padding(.horizontal, DiscoverLayout.margin)
            if model.topics.count > 1 {
                DiscoverTopicChips(topics: model.topics, selection: $selectedTopic)
            }
        }
        .padding(.top, DiscoverLayout.sectionGap - JimmyDesign.Spacing.md)
        .landingRow()

        if viewModel.charts.isEmpty {
            popularUnavailable
                .listRowSeparator(.hidden)
        } else {
            if viewModel.errorMessage != nil && !viewModel.isLoading {
                Label("Showing the last chart that loaded", systemImage: "clock.arrow.circlepath")
                    .font(.jimmy(.footnote))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                    .listRowSeparator(.hidden)
            }
            chartRows(Array(shows.prefix(Self.chartPreviewCount)), source: "landing", showRank: !viewModel.isLoading,
                      onOpen: openPodcast)
            if shows.count > Self.chartPreviewCount {
                Button("See All \(shows.count) Shows") {
                    selectedCatalog = topic.map { .topic($0) } ?? .popular
                }
                .font(.jimmy(.body))
                .frame(minHeight: JimmyDesign.minHit, alignment: .leading)
                .listRowSeparator(.hidden, edges: .bottom)
            }
            if viewModel.errorMessage != nil && !viewModel.isLoading {
                retryPopular
                    .listRowSeparator(.hidden)
            }
        }
    }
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
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
            } else {
                rows($selectedShow)
            }
        }
        .listStyle(.plain)
        .jimmyThemeCanvas(scrolls: true)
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


private extension View {
    /// A full-width landing module: it draws its own margins, so the row adds none and no separator.
    func landingRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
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
