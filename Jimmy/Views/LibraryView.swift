import SwiftUI
import os
import JimmyKit

struct LibraryView: View {
    private let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "LibraryView")
    @Environment(AppModel.self) private var appModel
    @Environment(ShellStore.self) private var shell
    @AppStorage("libraryViewMode") private var viewMode: LibraryViewMode = .shows
    @AppStorage("libraryShowOrder") private var showOrder: ShowOrder = .defaultOrder

    @State private var searchText: String = ""
    @State private var isAddingSamplePodcasts = false

    @State private var newEpisodeCounts: [UUID: Int] = [:]
    /// The newest episodes that match, and the search they answer. Nil until the first answer.
    @State private var recent: (search: String, ids: [UUID])?
    @State private var recentItems: [JimmyKit.EpisodeListItem]?
    @State private var downloadItems: [JimmyKit.EpisodeListItem]?

    @State private var selectedDestination: LibraryNavigationDestination?
    @Namespace private var libraryNamespace

    @State private var podcastToUnsubscribe: JimmyKit.Podcast?

    /// Narrowest a grid cell gets; three across on iPhone, fewer as text grows.
    @ScaledMetric(relativeTo: .subheadline) private var minimumCellWidth: CGFloat = 100

    enum LibraryViewMode: String, CaseIterable {
        case shows = "Shows"
        case episodes = "Episodes"
        case downloads = "Downloads"
    }

    var body: some View {
        mainContentView
            .jimmyThemeCanvas(scrolls: true)
            #if DEBUG
            .task(id: jimmyKitPodcasts.count) {
                if jimmyKitPodcasts.count >= 3 { ThemePreviewFixture.reportReady(screen: "library") }
            }
            #endif
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(searchPrompt).font(.jimmy(.body))
            )
            .toolbar {
                if isLoadingEpisodes {
                    ToolbarItem(placement: .topBarTrailing) {
                        DelayedProgressView()
                            .accessibilityLabel("Loading episodes")
                    }
                }
                if viewMode == .shows && !jimmyKitPodcasts.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Sort", systemImage: "arrow.up.arrow.down") {
                            Picker("Sort", selection: $showOrder) {
                                ForEach(ShowOrder.allCases, id: \.self) { order in
                                    Text(order.title).tag(order)
                                }
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShellMenu {
                        Button("Smart Playlists", systemImage: "music.note.list") {
                            selectedDestination = .smartPlaylists
                        }
                        .accessibilityIdentifier("library.smart-playlists")
                    }
                }
            }
            .onAppear {
                Task {
                    await handlePendingContentRouteIfNeeded()
                    await validateAndPreloadArtwork()
                }
            }
            .onChange(of: shell.pendingContentRoute?.id) { _, _ in
                Task { await handlePendingContentRouteIfNeeded() }
            }
            .onChange(of: shell.tabSelectionEventID) { _, _ in
                guard shell.selectedTab == .library, shell.pendingContentRoute == nil else { return }
                selectedDestination = nil
            }
            // One narrow read per view mode, only while it shows.
            .task(id: viewMode) { await followNewEpisodeCounts() }
            .task(id: viewMode == .episodes ? searchText : nil) { await followRecentEpisodes() }
            .episodeItems(for: viewMode == .episodes ? recent?.ids : nil, in: $recentItems)
            .task(id: viewMode == .downloads ? downloadIDs : nil) { await followDownloads() }
            .navigationDestination(item: $selectedDestination) { destination in
                switch destination {
                case .podcast(let podcastID, let cachedPodcast, let sourceID):
                    ResolvedPodcastDetailView(
                        podcastID: podcastID,
                        cachedPodcast: cachedPodcast,
                        sourceID: sourceID,
                        namespace: libraryNamespace
                    )
                case .episode(let episodeID, let cachedEpisode, let sourceID):
                    ResolvedEpisodeDetailView(
                        episodeID: episodeID,
                        cachedEpisode: cachedEpisode,
                        sourceID: sourceID,
                        namespace: libraryNamespace
                    )
                case .smartPlaylists:
                    SmartPlaylistsView()
                }
            }
            .alert(
                "Unfollow \(podcastToUnsubscribe?.title ?? String(localized: "Show"))?",
                isPresented: Binding(
                    get: { podcastToUnsubscribe != nil },
                    set: { if !$0 { podcastToUnsubscribe = nil } }
                ),
                presenting: podcastToUnsubscribe
            ) { podcast in
                Button("Cancel", role: .cancel) {}
                Button("Unfollow", role: .destructive) {
                    Task { await appModel.unsubscribe(podcast.id) }
                }
            } message: { _ in
                Text("This will remove the podcast from your library and delete all downloaded episodes.")
            }
    }

    // MARK: - Data

    /// The subscribed podcasts, kept current by `AppModel.podcasts` (observing JimmyKit's
    /// `Store` directly) — already sorted newest-episode-first. This is what fixed the
    /// "Add sample podcasts" empty-library bug: there's no separate cache to refresh.
    private var jimmyKitPodcasts: [JimmyKit.Podcast] { appModel.podcasts }

    private var searchPrompt: LocalizedStringKey {
        switch viewMode {
        case .shows: "Search Shows"
        case .episodes: "Search Episodes"
        case .downloads: "Search Downloads"
        }
    }

    private var isLoadingEpisodes: Bool {
        switch viewMode {
        case .shows: false
        case .episodes: recentItems == nil
        case .downloads: downloadItems == nil
        }
    }

    private var downloadIDs: Set<UUID> {
        Set((appModel.downloads?.states ?? [:]).keys)
    }

    /// The downloads matching the search text (episode or show title). Few enough to filter here.
    private var searchedDownloadItems: [JimmyKit.EpisodeListItem] {
        let items = downloadItems ?? []
        guard !searchText.isEmpty else { return items }
        let showTitles = Dictionary(jimmyKitPodcasts.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return items.filter { item in
            item.episode.title.localizedCaseInsensitiveContains(searchText)
                || (item.episode.podcastID.flatMap { showTitles[$0] }?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    private func openEpisode(_ item: JimmyKit.EpisodeListItem) {
        openEpisode(item, sourceID: "library-download-\(item.episode.id.uuidString)")
    }

    private func openEpisode(_ item: JimmyKit.EpisodeListItem, sourceID: String) {
        selectedDestination = .episode(
            id: item.id, cachedEpisode: item.asLegacyEpisodeWithPlaybackState(), sourceID: sourceID
        )
    }

    private var filteredPodcasts: [JimmyKit.Podcast] {
        let podcasts = showOrder.sorted(jimmyKitPodcasts)
        guard !searchText.isEmpty else { return podcasts }
        return podcasts.filter {
            $0.title.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
    }

    #if DEBUG
    private func deleteAllPodcasts() async {
        for podcast in jimmyKitPodcasts {
            await appModel.unsubscribe(podcast.id)
        }
    }
    #endif

    private func refreshLibrary() async {
        // `apply`'s writes land in the store, which the list on screen already observes, so there is
        // no separate reload.
        await appModel.refreshAll()
    }

    private func followNewEpisodeCounts() async {
        guard viewMode == .shows, let store = appModel.readyStore else { return }
        do {
            for try await counts in store.observeNewEpisodeCounts() { newEpisodeCounts = counts }
        } catch {
            logStopped(error)
        }
    }

    private func followRecentEpisodes() async {
        guard viewMode == .episodes, let store = appModel.readyStore else { return }
        let search = searchText
        do {
            // Waits for a pause in typing. Clearing the search answers at once.
            if !search.isEmpty, search != recent?.search { try await Task.sleep(for: .milliseconds(250)) }
            for try await ids in store.observeRecentEpisodeIDs(matching: search) { recent = (search, ids) }
        } catch {
            logStopped(error)
        }
    }

    private func followDownloads() async {
        guard viewMode == .downloads, let store = appModel.readyStore else { return }
        do {
            for try await items in store.observeLibraryEpisodes(among: downloadIDs) { downloadItems = items }
        } catch {
            logStopped(error)
        }
    }

    private func logStopped(_ error: any Error) {
        guard !Task.isCancelled else { return }
        logger.error("LibraryView: an observation stopped: \(error)")
    }

    // MARK: - Chrome

    /// The first row under the large title. In the navigation bar's center it would replace the
    /// large title and push the search field away.
    private var viewModePicker: some View {
        Picker("View", selection: $viewMode) {
            ForEach(LibraryViewMode.allCases, id: \.self) { mode in
                Text(LocalizedStringKey(mode.rawValue)).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private var refreshErrorsRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Couldn't refresh \(appModel.lastRefreshErrors.count) shows.")
                .foregroundStyle(.secondary)
            Spacer(minLength: JimmyDesign.Spacing.sm)
            Button("Try Again") {
                Task { await refreshLibrary() }
            }
        }
        .font(.jimmy(.footnote))
    }

    // MARK: - Content

    @ViewBuilder
    private var mainContentView: some View {
        if jimmyKitPodcasts.isEmpty {
            if appModel.hasLoadedPodcasts {
                emptyStateView
            } else {
                // Nothing until the store answers, rather than a spinner that replaces the page.
                Color.clear
            }
        } else if viewMode == .shows {
            ScrollView {
                VStack(alignment: .leading, spacing: JimmyDesign.Spacing.lg) {
                    pageHeader
                    showsGrid
                }
                .padding(.horizontal, JimmyDesign.Spacing.lg)
                .padding(.top, JimmyDesign.Spacing.sm)
                .padding(.bottom, JimmyDesign.Spacing.lg)
            }
            .refreshable { await refreshLibrary() }
            .overlay { contentUnavailableOverlay }
        } else {
            // A list, as on a show's page and in the Queue, so episode rows swipe. Its margins match the shows grid,
            // so the picker holds still when the view mode changes.
            List {
                Group {
                    pageHeader
                        .listRowInsets(.top, JimmyDesign.Spacing.sm)
                        .listRowSeparator(.hidden)
                    if viewMode == .episodes {
                        episodesList
                    } else {
                        LibraryDownloadsList(items: searchedDownloadItems, podcasts: jimmyKitPodcasts, onOpen: openEpisode)
                    }
                }
                .listRowInsets(.horizontal, JimmyDesign.Spacing.lg)
            }
            .listStyle(.plain)
            .refreshable { await refreshLibrary() }
            .overlay { contentUnavailableOverlay }
        }
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: JimmyDesign.Spacing.lg) {
            viewModePicker
            if !appModel.lastRefreshErrors.isEmpty {
                refreshErrorsRow
            }
        }
    }

    @ViewBuilder
    private var contentUnavailableOverlay: some View {
        switch viewMode {
        case .shows:
            if filteredPodcasts.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        case .downloads:
            if !isLoadingEpisodes && !searchedDownloadItems.contains(where: { appModel.downloadState(for: $0.id) != nil }) {
                if searchText.isEmpty {
                    JimmyUnavailableView(
                        "No Downloads",
                        systemImage: "arrow.down.circle",
                        description: Text("Episodes you download play without a connection and stay on this iPhone.")
                    )
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        case .episodes:
            // Names the search that was run, which trails the one being typed.
            if let recent, recentItems?.isEmpty == true {
                if recent.search.isEmpty {
                    JimmyUnavailableView(
                        "No Episodes",
                        systemImage: "waveform",
                        description: Text("Episodes from the shows you follow appear here.")
                    )
                } else {
                    ContentUnavailableView.search(text: recent.search)
                }
            }
        }
    }

    // MARK: - Shows Grid

    private var showsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: minimumCellWidth), spacing: JimmyDesign.Spacing.md, alignment: .top)],
            alignment: .leading,
            spacing: JimmyDesign.Spacing.xl
        ) {
            ForEach(filteredPodcasts) { podcast in
                let sourceID = "library-show-\(podcast.id.uuidString)"
                Button {
                    selectedDestination = .podcast(id: podcast.id, cachedPodcast: podcast.asLegacyPodcast(), sourceID: sourceID)
                } label: {
                    LibraryShowCell(
                        podcast: podcast,
                        newEpisodeCount: newEpisodeCounts[podcast.id] ?? 0,
                        transitionID: sourceID,
                        namespace: libraryNamespace
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    ShareLinkButtons(target: .show(podcast.asLegacyPodcast()))
                    Button("Unfollow", systemImage: "minus.circle", role: .destructive) {
                        podcastToUnsubscribe = podcast
                    }
                    #if DEBUG
                    Button("Unfollow All", systemImage: "trash", role: .destructive) {
                        Task { await deleteAllPodcasts() }
                    }
                    #endif
                }
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: "Unfollow") {
                    podcastToUnsubscribe = podcast
                }
            }
        }
    }

}

// MARK: - Episodes List

extension LibraryView {

    /// The most recent episodes across shows.
    private var episodesList: some View {
        let podcastsByID = Dictionary(jimmyKitPodcasts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ForEach(recentItems ?? []) { item in
            let sourceID = "library-episode-\(item.episode.id.uuidString)"
            LibraryEpisodeRow(item: item, podcast: item.episode.podcastID.flatMap { podcastsByID[$0] }) {
                openEpisode(item, sourceID: sourceID)
            }
            .matchedTransitionSource(id: sourceID, in: libraryNamespace)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        EmptyStateView(
            icon: "books.vertical",
            title: "No Shows Yet",
            subtitle: "Shows you follow appear here.",
            primaryAction: .init(label: "Browse Shows", systemImage: "magnifyingglass") {
                DeepLinkRouter.shared.navigate(to: .discover)
            },
            secondaryAction: .init(label: isAddingSamplePodcasts ? "Adding Sample Shows…" : "Add Sample Shows", systemImage: "plus") {
                guard !isAddingSamplePodcasts else { return }
                Task {
                    isAddingSamplePodcasts = true
                    await addSamplePodcasts()
                    isAddingSamplePodcasts = false
                }
            }
        )
    }

    // MARK: - Content Routes

    @MainActor
    private func handlePendingContentRouteIfNeeded() async {
        guard let route = shell.pendingContentRoute else { return }

        switch route {
        case .podcast(let podcastID):
            viewMode = .shows
            let cachedPodcast = jimmyKitPodcasts.first(where: { $0.id == podcastID })?.asLegacyPodcast()
            selectedDestination = .podcast(id: podcastID, cachedPodcast: cachedPodcast, sourceID: "library-show-\(podcastID.uuidString)")

        case .episode(let episodeID):
            viewMode = .episodes
            let cachedEpisode = recentItems?.first { $0.id == episodeID }?.asLegacyEpisodeWithPlaybackState()
            selectedDestination = .episode(id: episodeID, cachedEpisode: cachedEpisode, sourceID: "library-episode-\(episodeID.uuidString)")
        }

        shell.clearPendingContentRoute(route)
    }

    // MARK: - Helper Methods

    private func validateAndPreloadArtwork() async {
        let podcasts = jimmyKitPodcasts
        guard !podcasts.isEmpty else { return }

        let visiblePodcasts = Array(podcasts.prefix(9))
        let priorityURLs = Set(visiblePodcasts.compactMap { $0.artworkURL })

        if !priorityURLs.isEmpty {
            BulletproofImageCache.shared.preloadImages(urls: priorityURLs, size: .tile)
            let remainingURLs = Set(podcasts.compactMap { $0.artworkURL }).subtracting(priorityURLs)
            if !remainingURLs.isEmpty {
                Task(priority: .background) {
                    BulletproofImageCache.shared.preloadImages(urls: remainingURLs, size: .tile)
                }
            }
        }
    }

    /// Adds a handful of popular podcasts, in parallel, to help a new user get started — each
    /// one goes straight through `AppModel.subscribe(feedURL:)`, so it shows up in the grid the
    /// moment it's written (no separate "refresh the library" step needed).
    private func addSamplePodcasts() async {
        let sampleFeedURLs = [
            "https://feeds.nytimes.com/nyt/rss/podcasts/the-daily",
            "https://feeds.thisamericanlife.org/talpodcast",
            "https://feeds.serialpodcast.org/serial",
            "https://feeds.wnyc.org/radiolab",
            "https://feeds.npr.org/510289/podcast.xml"
        ].compactMap { URL(string: $0) }

        await withTaskGroup(of: Void.self) { group in
            for feedURL in sampleFeedURLs {
                group.addTask { _ = try? await appModel.subscribe(feedURL: feedURL) }
            }
        }
        // The list on screen observes the store, so the new shows' episodes need no separate reload.
    }
}
