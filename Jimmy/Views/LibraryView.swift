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

    @State private var allEpisodeItems: [JimmyKit.EpisodeListItem] = []
    @State private var newEpisodeCounts: [UUID: Int] = [:]
    @State private var isLoadingEpisodes = false
    @State private var episodesObservationTask: Task<Void, Never>?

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
                startObservingEpisodesIfNeeded()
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
            .onChange(of: jimmyKitPodcasts) { _, podcasts in
                newEpisodeCounts = LibraryShowCell.newEpisodeCounts(episodes: allEpisodeItems, podcasts: podcasts)
            }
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
                "Unfollow \(podcastToUnsubscribe?.title ?? "Show")?",
                isPresented: Binding(
                    get: { podcastToUnsubscribe != nil },
                    set: { if !$0 { podcastToUnsubscribe = nil } }
                ),
                presenting: podcastToUnsubscribe
            ) { podcast in
                Button("Cancel", role: .cancel) {}
                Button("Unfollow", role: .destructive) {
                    Task { await unsubscribe(podcast.id) }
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

    /// Every episode matching the search text (episode or show title), for Downloads.
    private var searchedEpisodeItems: [JimmyKit.EpisodeListItem] {
        guard !searchText.isEmpty else { return allEpisodeItems }
        let showTitles = Dictionary(jimmyKitPodcasts.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return allEpisodeItems.filter { item in
            item.episode.title.localizedCaseInsensitiveContains(searchText)
                || (item.episode.podcastID.flatMap { showTitles[$0] }?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    private func openEpisode(_ item: JimmyKit.EpisodeListItem) {
        openEpisode(item, sourceID: "library-download-\(item.episode.id.uuidString)")
    }

    private func openEpisode(_ item: JimmyKit.EpisodeListItem, sourceID: String) {
        let episode = item.asLegacyEpisode()
        let episodeWithState = EpisodeWithPlaybackState(
            episode: episode,
            playbackState: PlaybackState(
                episodeID: episode.id,
                position: item.progress?.position ?? 0,
                finished: item.progress?.isFinished ?? false,
                updatedAt: Date()
            )
        )
        selectedDestination = .episode(id: episode.id, cachedEpisode: episodeWithState, sourceID: sourceID)
    }

    private var filteredPodcasts: [JimmyKit.Podcast] {
        let podcasts = showOrder.sorted(jimmyKitPodcasts)
        guard !searchText.isEmpty else { return podcasts }
        return podcasts.filter {
            $0.title.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
    }

    /// The 100 most recent episodes, narrowed by the search text (episode or show title). The scan
    /// stops at the 100th match.
    private var recentEpisodeItems: [JimmyKit.EpisodeListItem] {
        Array(allEpisodeItems.lazy.filter(episodeSearchFilter()).prefix(100))
    }

    private var hasRecentEpisodes: Bool {
        allEpisodeItems.contains(where: episodeSearchFilter())
    }

    private func episodeSearchFilter() -> (JimmyKit.EpisodeListItem) -> Bool {
        guard !searchText.isEmpty else { return { _ in true } }
        let text = searchText
        let matchingShowIDs = Set(filteredPodcasts.map(\.id))
        return { item in
            item.episode.title.localizedCaseInsensitiveContains(text) ||
            item.episode.podcastID.map(matchingShowIDs.contains) == true
        }
    }

    private func unsubscribe(_ podcastID: UUID) async {
        await appModel.unsubscribe(podcastID)
        allEpisodeItems.removeAll { $0.episode.podcastID == podcastID }
    }

    #if DEBUG
    private func deleteAllPodcasts() async {
        for podcast in jimmyKitPodcasts {
            await appModel.unsubscribe(podcast.id)
        }
        allEpisodeItems = []
    }
    #endif

    private func refreshLibrary() async {
        // `apply`'s writes land in the store, which `episodesObservationTask` is already
        // subscribed to — no separate reload needed once this returns.
        await appModel.refreshAll()
    }

    /// Subscribes once to every episode across the whole library (joined with progress, queue
    /// membership, and download state), for the "Episodes" view mode and the grid's new-episode
    /// counts — re-emitted live as any of that changes, straight from `AppModel`'s `Store`.
    private func startObservingEpisodesIfNeeded() {
        guard episodesObservationTask == nil else { return }
        guard let stream = appModel.observeEpisodes(podcastID: nil) else { return }

        isLoadingEpisodes = true
        episodesObservationTask = Task {
            do {
                for try await items in stream {
                    allEpisodeItems = items
                    // The stream re-emits on every progress save, so count off the main actor and
                    // only touch the grid when a count changed.
                    let podcasts = jimmyKitPodcasts
                    let counts = await Task.detached(priority: .utility) {
                        LibraryShowCell.newEpisodeCounts(episodes: items, podcasts: podcasts)
                    }.value
                    if counts != newEpisodeCounts { newEpisodeCounts = counts }
                    isLoadingEpisodes = false
                }
            } catch {
                logger.error("LibraryView: observeEpisodes stopped: \(error)")
                isLoadingEpisodes = false
            }
        }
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
            Text("Couldn't refresh ^[\(appModel.lastRefreshErrors.count) show](inflect: true).")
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
            if isLoadingEpisodes {
                // Nothing until the store answers, rather than a spinner that replaces the page.
                Color.clear
            } else {
                emptyStateView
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
                        LibraryDownloadsList(items: searchedEpisodeItems, podcasts: jimmyKitPodcasts, onOpen: openEpisode)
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
            if !isLoadingEpisodes && !searchedEpisodeItems.contains(where: { appModel.downloadState(for: $0.id) != nil }) {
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
            if !isLoadingEpisodes && !hasRecentEpisodes {
                if searchText.isEmpty {
                    JimmyUnavailableView(
                        "No Episodes",
                        systemImage: "waveform",
                        description: Text("Episodes from the shows you follow appear here.")
                    )
                } else {
                    ContentUnavailableView.search(text: searchText)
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

    /// The most recent episodes across shows, as list rows that swipe like a show page's: queue actions from the
    /// leading edge, Mark Played and Download from the trailing edge.
    private var episodesList: some View {
        let items = recentEpisodeItems
        let podcastsByID = Dictionary(jimmyKitPodcasts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ForEach(items) { item in
            let podcast = item.episode.podcastID.flatMap { podcastsByID[$0] }
            let sourceID = "library-episode-\(item.episode.id.uuidString)"
            let episode = item.asLegacyEpisode()
            let playedLabel = episode.status.contains(.played) ? "Mark Unplayed" : "Mark Played"
            let playedImage = episode.status.contains(.played) ? "circle" : "checkmark.circle"
            EpisodeRow(
                style: .library,
                model: EpisodeRowModel(
                    item: item,
                    showTitle: podcast?.title,
                    showArtworkURL: podcast?.artworkURL,
                    playback: appModel.playback
                ),
                marksSeenWhenVisible: true,
                onOpen: { openEpisode(item, sourceID: sourceID) },
                trailing: { EmptyView() }
            )
            .matchedTransitionSource(id: sourceID, in: libraryNamespace)
            .swipeActions(edge: .leading) {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    Task { await appModel.playNext(item.episode.id) }
                }
                .tint(JimmyDesign.SwipeTint.playNext)
                Button("Add to Queue", systemImage: "text.badge.plus") { addToQueue(episode) }
                    .tint(JimmyDesign.SwipeTint.queue)
            }
            .swipeActions(edge: .trailing) {
                Button(playedLabel, systemImage: playedImage) { toggleFinished(episode) }
                    .tint(JimmyDesign.SwipeTint.played)
                EpisodeDownloadButton(episode: item.episode)
            }
            .contextMenu {
                Button("Play", systemImage: "play") {
                    Task { await playEpisode(episode) }
                }
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    addToQueue(episode)
                }
                Button(playedLabel, systemImage: playedImage) {
                    toggleFinished(episode)
                }
                ShareLinkButtons(target: .episode(item.episode))
            }
        }
    }

    private var recentEpisodesWithState: [EpisodeWithPlaybackState] {
        Array(allEpisodeItems.prefix(100)).map { item in
            EpisodeWithPlaybackState(
                episode: item.asLegacyEpisode(),
                playbackState: PlaybackState(
                    episodeID: item.episode.id,
                    position: item.progress?.position ?? 0,
                    finished: item.progress?.isFinished ?? false,
                    updatedAt: Date()
                )
            )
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

    // MARK: - Episode Actions

    private func playEpisode(_ episode: Jimmy.Episode) async {
        await appModel.play(episode.asPlaybackEpisode())
    }

    private func addToQueue(_ episode: Jimmy.Episode) {
        Task { await appModel.enqueue(episode.id) }
    }

    private func toggleFinished(_ episode: Jimmy.Episode) {
        Task {
            if episode.status.contains(.played) {
                await appModel.markUnplayed(episode.id)
            } else {
                await appModel.markPlayed(episode.id)
            }
        }
    }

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
            let cachedEpisode = recentEpisodesWithState.first(where: { $0.episode.id == episodeID })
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
            BulletproofImageCache.shared.preloadImages(urls: priorityURLs)
            let remainingURLs = Set(podcasts.compactMap { $0.artworkURL }).subtracting(priorityURLs)
            if !remainingURLs.isEmpty {
                Task(priority: .background) {
                    BulletproofImageCache.shared.preloadImages(urls: remainingURLs)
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
        // `episodesObservationTask` (started in `.onAppear`) picks up the newly-subscribed
        // podcasts' episodes on its own — no separate reload needed.
    }
}
