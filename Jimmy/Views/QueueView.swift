import SwiftUI
import TipKit
import JimmyKit

/// Renders `AppModel`'s queue (backed by JimmyKit's `Store`, the only queue now), resolved into
/// the rich per-row data (progress, played status, podcast artwork) straight from the `Store` —
/// the same `EpisodeListItem` pattern (via `observeQueueItems`) `PodcastEpisodeListView`/`LibraryView` use.
struct QueueView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(QueueArtworkHandoff.self) private var queueArtworkHandoff: QueueArtworkHandoff?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.jimmyTheme) private var theme
    private var palette: JimmyDesign.QueuePalette {
        .init(scheme: scheme, theme: theme.palette, increased: contrast == .increased)
    }
    @State private var editMode: EditMode = .inactive
    @State private var artworkPresentation = QueueArtworkPresentation()
    private var episodes: [Episode] {
        get { artworkPresentation.shown.episodes }
        nonmutating set { artworkPresentation.shown.episodes = newValue }
    }
    /// False until the store's first answer, so launch never flashes "Queue Is Empty" over a full queue.
    @State private var hasLoaded = false
    @Namespace private var queueNamespace
    @State private var selectedEpisodeDestination: QueueNavigationDestination?
    @State private var showingSuggestions = false
    /// The last removal, kept for a few seconds so it can be undone.
    @State private var lastRemoval: QueueRemoval?
    @State private var isConfirmingClearAll = false
    @State private var reorder = QueueReorder()
    /// Haptic triggers: one tick per removal, a firmer one per reorder drop.
    @State private var removals = 0
    @State private var drops = 0

    var body: some View {
        queueContent
            // Over the empty page too: clearing can take the last episodes away.
            .safeAreaInset(edge: .bottom) { undoBar }
            .motionGated(.snappy, value: lastRemoval?.id)
            .navigationTitle("Queue")
            .sensoryFeedback(.impact(weight: .light), trigger: removals)
            .sensoryFeedback(.impact(weight: .medium), trigger: drops)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !episodes.isEmpty {
                        EditButton()
                            .popoverTip(QueueReorderTip(), arrowEdge: .top)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShellMenu {
                        if !episodes.isEmpty { queueActions }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingSuggestions = true
                    } label: {
                        Label("Suggestions", systemImage: "lightbulb")
                    }
                }
            }
            .confirmationDialog("Clear the Queue?", isPresented: $isConfirmingClearAll, titleVisibility: .visible) {
                Button("Clear All", role: .destructive) {
                    Task { await appModel.clearQueue() }
                }
            } message: {
                Text("Every episode leaves the queue. Your shows and progress stay.")
            }
            .sheet(isPresented: $showingSuggestions) {
                NavigationStack {
                    SuggestionsView()
                }
                .shareLinkHost()
            }
            .task {
                guard let stream = appModel.observeQueueItems() else {
                    hasLoaded = true
                    return
                }
                do {
                    // The observation already returns queue order, so it is the list's only source.
                    for try await items in stream {
                        let dragging = reorder.isActive
                        artworkPresentation.receive(QueueArtworkSnapshot(items), whileDragging: dragging)
                        if !dragging { hasLoaded = true }
                    }
                } catch {
                    // The observation stopped (e.g. the store closed); the queue just stops updating.
                }
            }
            .onChange(of: reorder.isActive) { _, dragging in
                if !dragging { artworkPresentation.releaseHeldWithoutDrop() }
            }
            .navigationDestination(item: $selectedEpisodeDestination) { destination in
                EpisodeDetailView(episodeWithState: destination.episode, marksEpisodeSeen: true)
                    .navigationTransition(.zoom(sourceID: destination.sourceID, in: queueNamespace))
            }
            .environment(\.editMode, $editMode)
    }

    // MARK: - View Components

    @ViewBuilder
    private var queueContent: some View {
        if !hasLoaded {
            Color.clear
        } else if episodes.isEmpty {
            if palette.isNamed {
                emptyQueue.foregroundStyle(palette.text, palette.muted)
                    .background { palette.canvas.ignoresSafeArea() }
            } else {
                emptyQueue
            }
        } else {
            queueList
        }
    }

    private var emptyQueue: some View {
        EmptyStateView(
            icon: "list.bullet",
            title: "Queue Is Empty",
            subtitle: "Episodes you add appear here.",
            primaryAction: .init(label: "Browse Shows", systemImage: "magnifyingglass") {
                DeepLinkRouter.shared.navigate(to: .discover)
            }
        )
    }

    private var currentFirst: Bool {
        reorder.currentFirstAtLift ?? (episodes.first?.id == appModel.playback?.currentEpisode?.id)
    }

    private var queueList: some View {
        List {
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.md) {
                summary
                if !editMode.isEditing {
                    Group {
                        if currentFirst {
                            heading("Now Playing", icon: "waveform")
                        } else {
                            heading("Up Next", icon: "text.line.first.and.arrowtriangle.forward")
                        }
                    }
                    // Its place is kept while a row is dragged, so nothing jumps, but it may not be true then.
                    .opacity(reorder.id == nil ? 1 : 0)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            Section {
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    row(for: episode, at: index)
                }
                .onMove(perform: editMode.isEditing ? editMove : nil)
                .onDelete { offsets in
                    remove(offsets.map { episodes[$0].id })
                }
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        #if DEBUG
        .onAppear { LaunchTimeline.contentAppeared() }
        #endif
        .scrollContentBackground(.hidden)
        .background {
            QueueLight(urls: lightSources)
        }
        .gesture(QueueReorderPress(
            reorder: reorder,
            rows: $artworkPresentation.shown.episodes,
            isEnabled: !editMode.isEditing,
            currentFirst: currentFirst,
            onLand: dragLanded
        ))
        .onGeometryChange(for: CGRect.self) { proxy in
            // List rows do not reliably expose a SwiftUI .scrollView ancestor.
            // Measure the actual Queue clipping area in the same space as the art.
            let frame = proxy.frame(in: .global)
            let insets = proxy.safeAreaInsets
            return CGRect(x: frame.minX, y: frame.minY + insets.top, width: frame.width,
                          height: max(0, frame.height - insets.top - insets.bottom))
        } action: { frame in
            queueArtworkHandoff?.updateQueueViewport(frame)
        }
        .onDisappear {
            queueArtworkHandoff?.updateQueueViewport(nil)
        }
        .onScrollPhaseChange { _, phase in
            if phase != .idle { queueArtworkHandoff?.invalidate() }
        }
        .overlay {
            QueueReorderGhost(reorder: reorder, row: ghostRow)
        }
    }

    /// The queue's own actions, first in the one More menu (Settings and the rest follow).
    @ViewBuilder
    private var queueActions: some View {
        Section {
            Button {
                remove(episodes.filter { $0.status.contains(.played) }.map(\.id))
            } label: {
                Label("Clear Played", systemImage: "checkmark.circle")
            }
            Button {
                Task { await appModel.shuffleQueue() }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            Button(role: .destructive) {
                isConfirmingClearAll = true
            } label: {
                Label("Clear All", systemImage: "trash")
            }
        }
    }

    /// "Removed “Title”  Undo", or how many, over the bottom of the page for five seconds after a removal.
    @ViewBuilder
    private var undoBar: some View {
        if let removal = lastRemoval {
            let content = HStack {
                Group {
                    if removal.episodes.count == 1, let episode = removal.episodes.first {
                        Text("Removed “\(episode.title)”")
                    } else {
                        Text("Removed \(removal.episodes.count) episodes")
                    }
                }
                .lineLimit(1)
                Spacer(minLength: JimmyDesign.Spacing.sm)
                Button("Undo", action: undoRemoval)
                    .font(.jimmy(.subheadline, weight: .semibold))
            }
            .font(.jimmy(.subheadline))
            .padding(.horizontal, JimmyDesign.Spacing.lg)
            .padding(.vertical, JimmyDesign.Spacing.md)
            undoChrome(content)
                .padding(.horizontal, JimmyDesign.Spacing.lg)
                .padding(.bottom, JimmyDesign.Spacing.sm)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: removal.id) {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    Motion.animate(.snappy) { lastRemoval = nil }
                }
        }
    }

    @ViewBuilder
    private func undoChrome<Content: View>(_ content: Content) -> some View {
        if let outline = palette.outline {
            content.foregroundStyle(palette.text)
                .tint(palette.signal)
                .background(palette.row, in: .capsule)
                .overlay { Capsule().strokeBorder(outline, lineWidth: 1).allowsHitTesting(false) }
        } else {
            content.glassEffect(.regular, in: .capsule)
        }
    }

    private func row(for episode: Episode, at index: Int) -> some View {
        let model = rowModel(for: episode)
        let sourceID = "queue-episode-\(episode.id.uuidString)"
        let open = { showDetail(for: episode, sourceID: sourceID) }
        let isSlot = reorder.id == episode.id

        return VStack(alignment: .leading, spacing: 0) {
            EpisodeRow(style: .queue, model: model, marksSeenWhenVisible: !isSlot, onOpen: open) {
                rowControls(episode, model: model)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        reorder.controlFrames[episode.id] = $0
                    }
            }
            .padding(.horizontal, JimmyDesign.Spacing.md)
            .padding(.vertical, JimmyDesign.Spacing.xs)
            .opacity(isSlot ? 0 : 1)
            .background { QueueCard(current: model.isCurrent, slot: isSlot) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                reorder.frames[episode.id] = $0
            }
            .onDisappear {
                reorder.frames[episode.id] = nil
                reorder.controlFrames[episode.id] = nil
            }
            .background { QueueScrollViewProbe(reorder: reorder) }
            .matchedTransitionSource(id: sourceID, in: queueNamespace)
            .accessibilityHidden(isSlot)

            if index == 0, currentFirst, episodes.count > 1, !editMode.isEditing {
                heading("Up Next", icon: "text.line.first.and.arrowtriangle.forward")
                    .padding(.top, JimmyDesign.Spacing.lg)
                    .opacity(reorder.id == nil ? 1 : 0)
            }
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .leading) {
            playNextButton(episode)
            playedButton(episode)
        }
        // A full swipe would remove at once; Remove has to be tapped.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            removeButton(episode)
            downloadButton(episode)
        }
    }

    // MARK: - Row Actions

    private func playNextButton(_ episode: Episode) -> some View {
        Button {
            Task { await appModel.playNext(episode.id) }
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        .tint(JimmyDesign.SwipeTint.playNext)
    }

    private func playedButton(_ episode: Episode) -> some View {
        let isPlayed = episode.status.contains(.played)
        return Button {
            Task {
                if isPlayed {
                    await appModel.markUnplayed(episode.id)
                } else {
                    await appModel.markPlayed(episode.id)
                }
            }
        } label: {
            Label(isPlayed ? "Mark Unplayed" : "Mark Played", systemImage: isPlayed ? "circle" : "checkmark.circle")
        }
        .tint(JimmyDesign.SwipeTint.played)
    }

    private func removeButton(_ episode: Episode) -> some View {
        Button(role: .destructive) {
            remove([episode.id])
        } label: {
            Label("Remove from Queue", systemImage: "minus.circle")
        }
    }

    /// The download action from PR #22, now a native swipe action: Download, Cancel Download while it
    /// runs, Remove Download once it's on the device.
    @ViewBuilder
    private func downloadButton(_ episode: Episode) -> some View {
        switch appModel.downloadState(for: episode.id) {
        case nil, .failed:
            Button {
                appModel.download(episode.asPlaybackEpisode())
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
            .tint(JimmyDesign.SwipeTint.download)
        case .queued, .downloading:
            Button {
                appModel.cancelDownload(episode.id)
            } label: {
                Label("Cancel Download", systemImage: "xmark.circle")
            }
            .tint(JimmyDesign.SwipeTint.download)
        case .done:
            Button {
                appModel.deleteDownload(episode.id)
            } label: {
                Label("Remove Download", systemImage: "trash")
            }
        }
    }

    private func showDetail(for episode: Episode, sourceID: String) {
        guard !editMode.isEditing, reorder.allowsTap else { return }
        queueArtworkHandoff?.invalidate()
        selectedEpisodeDestination = QueueNavigationDestination(
            episode: EpisodeWithPlaybackState(
                episode: episode,
                playbackState: PlaybackState(
                    episodeID: episode.id,
                    position: episode.playbackPosition,
                    finished: episode.status.contains(.played),
                    updatedAt: Date()
                )
            ),
            sourceID: sourceID
        )
    }

    /// Plays the episode, or pauses and resumes it when it's the one already in the player.
    private func play(_ episode: Episode, isCurrent: Bool, fromExplicitButton: Bool = false) {
        guard !editMode.isEditing, reorder.allowsTap else { return }
        // Preserve gesture timing for burst detection, but don't notify artwork
        // observers before submitting the existing playback task.
        let tappedAt = ContinuousClock.now
        Task {
            let handoff = queueArtworkHandoff
            // Snapshot the visible source before playback can promote the row.
            // There is no suspension between the snapshot and the request.
            let token = handoff?.tapped(
                episodeID: fromExplicitButton && !isCurrent ? episode.id : nil,
                currentEpisodeID: appModel.playback?.currentEpisode?.id,
                reduceMotion: reduceMotion,
                at: tappedAt
            )
            if isCurrent {
                await appModel.playback?.togglePlayPause()
            } else {
                await appModel.play(episode.asPlaybackEpisode())
                if let token {
                    await handoff?.accepted(token) {
                        appModel.playback?.currentEpisode?.id == episode.id
                            && ShellStore.shared.selectedTab == .queue
                            && ShellStore.shared.presentation == nil
                            && ShellStore.shared.sheet == nil
                            && selectedEpisodeDestination == nil
                            && !editMode.isEditing
                    }
                }
            }
        }
    }

    private func remove(_ episodeIDs: [UUID]) {
        let removed = episodes.filter { episodeIDs.contains($0.id) }
        guard !removed.isEmpty else { return }
        removals += 1
        lastRemoval = QueueRemoval(episodes: removed, order: episodes.map(\.id))
        episodes.removeAll { episodeIDs.contains($0.id) }
        Task { await appModel.dequeue(episodeIDs) }
    }

    /// Puts the last removed episodes back where they were.
    private func undoRemoval() {
        guard let removal = lastRemoval else { return }
        lastRemoval = nil
        Task { await appModel.restoreToQueue(removal.episodes.map(\.id), order: removal.order) }
    }

    // MARK: - Data

    private var podcastsByID: [UUID: JimmyKit.Podcast] {
        Dictionary(appModel.podcasts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// "4 episodes · 2 h 14 min left"
    private var summary: some View {
        let count = String(localized: "\(episodes.count) episodes")
        let remaining = episodes
            .filter { !$0.status.contains(.played) }
            .reduce(0) { $0 + $1.remainingTime }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: JimmyDesign.Spacing.lg) {
                Label(count, systemImage: "list.bullet")
                if remaining > 0 {
                    Label(QueueTimeFormat.timeLeft(remaining), systemImage: "clock")
                }
            }
            Text(remaining > 0 ? QueueTimeFormat.line([count, QueueTimeFormat.timeLeft(remaining)]) : count)
        }
        .font(.jimmy(.subheadline, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(palette.text, palette.muted)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rows and reordering

extension QueueView {
    private func rowModel(for episode: Episode) -> EpisodeRowModel {
        let podcast = episode.podcastID.flatMap { podcastsByID[$0] }
        return EpisodeRowModel(
            episode: episode,
            showTitle: podcast?.title,
            showArtworkURL: artworkPresentation.shown.artwork(for: episode),
            playback: appModel.playback
        )
    }

    /// The lifted copy matches the row, including the visual controls. The overlay takes no input.
    @ViewBuilder
    private func ghostRow(_ id: UUID) -> some View {
        if let episode = artworkPresentation.shown.ghost(id) {
            let model = rowModel(for: episode)
            EpisodeRow(style: .queue, model: model, onOpen: {}, trailing: { rowControls(episode, model: model) })
                .padding(.horizontal, JimmyDesign.Spacing.md)
                .padding(.vertical, JimmyDesign.Spacing.xs)
                .background { QueueCard(current: model.isCurrent, slot: false) }
                // The copy isn't the row's artwork: registering it would take the play handoff's source away.
                .environment(nil as QueueArtworkHandoff?)
        }
    }

    /// Applies a drop locally right away, then persists it with the same `moveInQueue` call the old
    /// drag and drop used. The haptic fires on the drop, not during the drag.
    private func move(from source: IndexSet, to destination: Int) {
        guard let fromIndex = source.first, episodes.indices.contains(fromIndex) else { return }
        let movedEpisodeID = episodes[fromIndex].id
        let newIndex = destination > fromIndex ? destination - 1 : destination
        guard newIndex != fromIndex else { return }
        episodes.move(fromOffsets: source, toOffset: destination)
        commitDrop(movedEpisodeID)
    }

    private var editMove: (IndexSet, Int) -> Void {
        { move(from: $0, to: $1) }
    }

    /// A drag has landed. The queue may have changed while it was held, so the episode goes after the nearest row
    /// above it that is still queued, in the latest queue; one that left the queue meanwhile stays gone.
    private func dragLanded(_ episodeID: UUID, moved: Bool) {
        if let rowsAbove = artworkPresentation.land(episodeID, moved: moved) {
            commitDrop(episodeID, rowsAbove: rowsAbove)
        }
    }

    /// The store places the episode after the nearest surviving row above the user's drop.
    private func commitDrop(_ episodeID: UUID, rowsAbove: [UUID]? = nil) {
        let rowsAbove = rowsAbove ?? episodes.prefix { $0.id != episodeID }.reversed().map(\.id)
        drops += 1
        Task {
            await appModel.moveInQueue(episodeID, after: rowsAbove)
            await QueueReorderTip.reorderedQueue.donate()
        }
    }
}

// MARK: - Row pieces

extension QueueView {
    @ViewBuilder
    private func rowControls(_ episode: Episode, model: EpisodeRowModel) -> some View {
        if !editMode.isEditing {
            VStack(spacing: 0) {
                playPauseButton(episode, model: model)
                EpisodeMoreMenu(glyphTint: palette.muted) {
                    episodeActions(episode, model: model)
                }
                .tint(palette.muted)
                .accessibilityLabel("More actions for \(episode.title)")
                .accessibilityIdentifier("queue.more.\(episode.id)")
            }
        }
    }

    /// Play or Pause, directly above More in the trailing control column.
    @ViewBuilder
    private func playPauseButton(_ episode: Episode, model: EpisodeRowModel) -> some View {
        if !editMode.isEditing {
            Button {
                play(episode, isCurrent: model.isCurrent, fromExplicitButton: true)
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.jimmy(.footnote, weight: .bold))
                    .foregroundStyle(model.isCurrent ? palette.currentControlInk : palette.controlInk)
                    .frame(width: 30, height: 30)
                    .background(model.isCurrent ? palette.currentControl : palette.control, in: .circle)
                    .overlay {
                        if !model.isCurrent, let outline = palette.outline {
                            Circle().strokeBorder(outline, lineWidth: 1).allowsHitTesting(false)
                        }
                    }
                    .hitTarget()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("queue.play.\(episode.id)")
        }
    }

    @ViewBuilder
    private func episodeActions(_ episode: Episode, model: EpisodeRowModel) -> some View {
        Button {
            play(episode, isCurrent: model.isCurrent)
        } label: {
            Label(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause" : "play")
        }
        .accessibilityIdentifier("queue.menu-play.\(episode.id)")
        playNextButton(episode)
        Button {
            Task { await appModel.moveToBottom(episode.id) }
        } label: {
            Label("Move to End", systemImage: "arrow.down.to.line")
        }
        playedButton(episode)
        downloadButton(episode)
        ShareLinkButtons(target: .episode(episode.asPlaybackEpisode()))
        Divider()
        removeButton(episode)
    }

    private func heading(_ text: LocalizedStringKey, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.jimmy(.headline, weight: .bold))
            .foregroundStyle(palette.text, palette.muted)
            .accessibilityAddTraits(.isHeader)
    }

    private var lightSources: [URL] {
        guard let current = appModel.playback?.currentEpisode else { return [] }
        return EpisodeArtworkLoader.candidates(episode: current.artworkURL,
                                               show: current.podcastID.flatMap { podcastsByID[$0]?.artworkURL })
    }
}

/// Episodes taken out of the Queue together, with the whole Queue as it was before.
private struct QueueRemoval {
    let id = UUID()
    let episodes: [Episode]
    let order: [UUID]
}

private struct QueueNavigationDestination: Identifiable, Hashable {
    let episode: EpisodeWithPlaybackState
    let sourceID: String

    var id: String {
        episode.episode.id.uuidString
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(episode.episode.id)
        hasher.combine(sourceID)
    }

    static func == (lhs: QueueNavigationDestination, rhs: QueueNavigationDestination) -> Bool {
        lhs.episode.episode.id == rhs.episode.episode.id && lhs.sourceID == rhs.sourceID
    }
}

#Preview {
    QueueView()
}

private struct QueueCard: View {
    let current: Bool
    let slot: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @Environment(\.jimmyTheme) private var theme

    var body: some View {
        let palette = JimmyDesign.QueuePalette(scheme: scheme, theme: theme.palette, increased: contrast == .increased)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let isHighContrast = contrast == .increased
        Group {
            if slot {
                shape.fill(palette.current)
            } else if current && !palette.isNamed && !isHighContrast && !reduceTransparency {
                shape.fill(LinearGradient(colors: [palette.currentLight, palette.current],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                shape.fill(current ? palette.current : palette.row)
            }
        }
        .overlay {
            let edge = palette.outline ?? (slot ? palette.signal : Color.primary.opacity(isHighContrast ? 0.26 : 0.12))
            shape.strokeBorder(edge, style: StrokeStyle(lineWidth: slot || isHighContrast ? 1 : 1 / displayScale,
                                                        dash: slot ? [5, 5] : []))
        }
    }
}

private struct QueueLight: View {
    let urls: [URL]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.jimmyTheme) private var theme
    /// The loader every artwork view uses, so the light fetches by the same rules as the covers on screen.
    @State private var loader = EpisodeArtworkLoader()
    @State private var tint: Color?

    var body: some View {
        let palette = JimmyDesign.QueuePalette(scheme: scheme, theme: theme.palette, increased: contrast == .increased)
        let showsArtworkWash = !palette.isNamed && !reduceTransparency && contrast != .increased
        let image = showsArtworkWash ? loader.displayImage(for: urls) : nil
        return palette.canvas
            .overlay {
                if showsArtworkWash, let tint, image != nil {
                    RadialGradient(colors: [tint.opacity(scheme == .dark ? 0.1 : 0.06), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 410)
                }
            }
            .ignoresSafeArea()
            .task(id: showsArtworkWash ? urls : []) {
                guard showsArtworkWash else { return }
                await loader.resolve(urls)
            }
            .task(id: image.map(ObjectIdentifier.init)) {
                guard let image else { tint = nil; return }
                let color = await ArtworkColorExtractor.dominantColor(of: image)
                guard !Task.isCancelled else { return }
                tint = color
            }
            .motionGated(.easeInOut(duration: 0.55), value: tint)
    }
}
