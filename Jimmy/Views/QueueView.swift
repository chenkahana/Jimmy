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
    @State private var editMode: EditMode = .inactive
    @State private var episodes: [Episode] = []
    /// False until the store's first answer, so launch never flashes "Queue Is Empty" over a full queue.
    @State private var hasLoaded = false
    @Namespace private var queueNamespace
    @State private var selectedEpisodeDestination: QueueNavigationDestination?
    @State private var showingSuggestions = false
    /// The last removal, kept for a few seconds so it can be undone: the episode and its place (1 = first).
    @State private var lastRemoval: (episode: Episode, position: Int)?
    @State private var isConfirmingClearAll = false
    @State private var reorder = QueueReorder()
    /// The store's latest queue, kept while a drag owns the order and applied when it lands.
    @State private var heldQueue: [Episode]?
    /// Haptic triggers: one tick per removal, a firmer one per reorder drop.
    @State private var removals = 0
    @State private var drops = 0

    var body: some View {
        queueContent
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
            }
            .task {
                guard let stream = appModel.observeQueueItems() else {
                    hasLoaded = true
                    return
                }
                do {
                    // The observation already returns queue order, so it is the list's only source.
                    for try await items in stream {
                        // A drag owns the order until it lands, which applies the latest queue.
                        guard !reorder.isActive else {
                            heldQueue = items.map { $0.asLegacyEpisode() }
                            continue
                        }
                        episodes = items.map { $0.asLegacyEpisode() }
                        hasLoaded = true
                    }
                } catch {
                    // The observation stopped (e.g. the store closed); the queue just stops updating.
                }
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
            EmptyStateView(
                icon: "list.bullet",
                title: "Queue Is Empty",
                subtitle: "Episodes you add appear here.",
                primaryAction: .init(label: "Browse Shows", systemImage: "magnifyingglass") {
                    DeepLinkRouter.shared.navigate(to: .discover)
                }
            )
        } else {
            queueList
        }
    }

    /// One plain list in play order. Hold and drag reorders with the board's motion (`QueueReorder`), and Edit
    /// reorders with the native handles; swipes and the context menu hold the per-episode actions. The summary is a
    /// row after the last episode rather than a section footer, because plain-list footers stick to the bottom edge
    /// over a long queue.
    private var queueList: some View {
        List {
            Section {
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    row(for: episode, at: index)
                }
                .onMove(perform: editMode.isEditing ? editMove : nil)
                .onDelete { offsets in
                    for episodeID in offsets.map({ episodes[$0].id }) {
                        remove(episodeID)
                    }
                }

                Text(summary)
                    .font(.jimmy(.footnote))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                    .monospacedDigit()
                    .listRowSeparator(.hidden)
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .modifier(QueueReorderPress(
            reorder: reorder,
            rows: $episodes,
            isEnabled: !editMode.isEditing,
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
        .onDisappear { queueArtworkHandoff?.updateQueueViewport(nil) }
        .onScrollPhaseChange { _, phase in
            if phase != .idle { queueArtworkHandoff?.invalidate() }
        }
        .overlay {
            QueueReorderGhost(reorder: reorder, row: ghostRow)
        }
        .safeAreaInset(edge: .bottom) { undoBar }
        .motionGated(.snappy, value: lastRemoval?.episode.id)
    }

    /// The queue's own actions, first in the one More menu (Settings and the rest follow).
    @ViewBuilder
    private var queueActions: some View {
        Section {
            Button {
                Task { await clearPlayedEpisodes() }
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

    /// "Removed “Title”  Undo" over the bottom of the list for five seconds after a removal.
    @ViewBuilder
    private var undoBar: some View {
        if let removal = lastRemoval {
            HStack {
                Text("Removed “\(removal.episode.title)”")
                    .lineLimit(1)
                Spacer(minLength: JimmyDesign.Spacing.sm)
                Button("Undo", action: undoRemoval)
                    .font(.jimmy(.subheadline, weight: .semibold))
            }
            .font(.jimmy(.subheadline))
            .padding(.horizontal, JimmyDesign.Spacing.lg)
            .padding(.vertical, JimmyDesign.Spacing.md)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, JimmyDesign.Spacing.lg)
            .padding(.bottom, JimmyDesign.Spacing.sm)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: removal.episode.id) {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                Motion.animate(.snappy) { lastRemoval = nil }
            }
        }
    }

    private func row(for episode: Episode, at index: Int) -> some View {
        let model = rowModel(for: episode)
        let sourceID = "queue-episode-\(episode.id.uuidString)"
        let open = { showDetail(for: episode, sourceID: sourceID) }
        let isSlot = reorder.id == episode.id

        return VStack(alignment: .leading, spacing: 0) {
            if let heading = boundaryHeading(at: index) {
                Text(heading)
                    .font(.jimmy(.footnote, weight: .semibold))
                    .foregroundStyle(JimmyDesign.Palette.mutedText)
                    .padding(.top, JimmyDesign.Spacing.sm)
                    // Its place is kept while a row is dragged, so nothing jumps, but it may not be true then.
                    .opacity(reorder.id == nil ? 1 : 0)
                    .accessibilityAddTraits(.isHeader)
            }
            EpisodeRow(style: .queue, model: model, marksSeenWhenVisible: !isSlot, onOpen: open, trailing: { playPauseButton(episode, model: model) })
            // While lifted, the row is the slot its copy will land in.
            .opacity(isSlot ? 0 : 1)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.accentColor.opacity(isSlot ? 0.08 : 0))
                    .padding(-12)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { reorder.frames[episode.id] = $0 }
            .onDisappear { reorder.frames[episode.id] = nil }
            .background { QueueScrollViewProbe(reorder: reorder) }
            // On the row itself, so the long-press preview is the episode alone, not its heading.
            .contextMenu { contextActions(episode, model: model) }
            .matchedTransitionSource(id: sourceID, in: queueNamespace)
            // Open and Play/Pause are sibling controls for touch; VoiceOver gets one stop per
            // episode, which opens it, with Play or Pause as a named action.
            .accessibilityRepresentation {
                Button(model.accessibilityLabel(for: .queue), action: open)
                    .accessibilityHint("Shows episode details")
                    .accessibilityAction(named: model.isPlaying ? "Pause" : "Play") {
                        play(episode, isCurrent: model.isCurrent)
                    }
            }
        }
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
            remove(episode.id)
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

    private func remove(_ episodeID: UUID) {
        removals += 1
        if let index = episodes.firstIndex(where: { $0.id == episodeID }) {
            lastRemoval = (episodes[index], index + 1)
        }
        episodes.removeAll { $0.id == episodeID }
        Task { await appModel.dequeue(episodeID) }
    }

    /// Puts the last removed episode back where it was.
    private func undoRemoval() {
        guard let removal = lastRemoval else { return }
        lastRemoval = nil
        Task { await appModel.enqueue(removal.episode.id, at: removal.position) }
    }

    // MARK: - Data

    private var podcastsByID: [UUID: JimmyKit.Podcast] {
        Dictionary(appModel.podcasts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// "4 episodes · 2 h 14 min left"
    private var summary: String {
        let count = episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes"
        let remaining = episodes
            .filter { !$0.status.contains(.played) }
            .reduce(0) { $0 + $1.remainingTime }
        guard remaining > 0 else { return count }
        return "\(count) · \(QueueTimeFormat.duration(remaining)) left"
    }

    private func clearPlayedEpisodes() async {
        let playedEpisodeIDs = episodes.filter { $0.status.contains(.played) }.map(\.id)
        for episodeID in playedEpisodeIDs {
            await appModel.dequeue(episodeID)
        }
    }
}

// MARK: - Rows and reordering

extension QueueView {
    private func rowModel(for episode: Episode) -> EpisodeRowModel {
        let podcast = episode.podcastID.flatMap { podcastsByID[$0] }
        return EpisodeRowModel(
            episode: episode,
            showTitle: podcast?.title,
            showArtworkURL: podcast?.artworkURL,
            playback: appModel.playback
        )
    }

    /// The lifted copy: the same row, without its actions.
    @ViewBuilder
    private func ghostRow(_ id: UUID) -> some View {
        if let episode = episodes.first(where: { $0.id == id }) {
            let model = rowModel(for: episode)
            EpisodeRow(style: .queue, model: model, onOpen: {}, trailing: { playPauseButton(episode, model: model) })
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
        let latest = heldQueue ?? episodes
        heldQueue = nil
        guard moved, let dragged = latest.first(where: { $0.id == episodeID }) else {
            episodes = latest
            return
        }
        var order = latest.filter { $0.id != episodeID }
        let above = episodes.prefix { $0.id != episodeID }.reversed()
            .lazy.compactMap { row in order.firstIndex { $0.id == row.id } }.first
        order.insert(dragged, at: above.map { $0 + 1 } ?? 0)
        commitDrop(episodeID)
        episodes = order
    }

    /// Saves a drop that `episodes` already shows. The store places the episode after the nearest row above it
    /// that is still queued when the write runs, in case the queue changed since.
    private func commitDrop(_ episodeID: UUID) {
        let rowsAbove = episodes.prefix { $0.id != episodeID }.reversed().map(\.id)
        drops += 1
        Task {
            await appModel.moveInQueue(episodeID, after: rowsAbove)
            await QueueReorderTip.reorderedQueue.donate()
        }
    }
}

// MARK: - Row pieces

extension QueueView {
    /// Play or Pause, a sibling of the row's open button; hidden while editing, as before.
    @ViewBuilder
    private func playPauseButton(_ episode: Episode, model: EpisodeRowModel) -> some View {
        if !editMode.isEditing {
            Button {
                play(episode, isCurrent: model.isCurrent, fromExplicitButton: true)
            } label: {
                Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.jimmy(.title))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .hitTarget()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
        }
    }

    @ViewBuilder
    private func contextActions(_ episode: Episode, model: EpisodeRowModel) -> some View {
        Button {
            play(episode, isCurrent: model.isCurrent)
        } label: {
            Label(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause" : "play")
        }
        playNextButton(episode)
        Button {
            Task { await appModel.moveToBottom(episode.id) }
        } label: {
            Label("Move to End", systemImage: "arrow.down.to.line")
        }
        playedButton(episode)
        downloadButton(episode)
        Divider()
        removeButton(episode)
    }

    /// "Now Playing" over the first row and "Up Next" over the second, only while the episode in the
    /// player is first in the queue, which is where playing puts it. Otherwise the list stays one
    /// run in queue order and the loaded episode is marked in its own row.
    private func boundaryHeading(at index: Int) -> String? {
        // Hidden while editing, so a dragged row never carries a heading to a place it isn't true.
        guard !editMode.isEditing,
              let currentID = appModel.playback?.currentEpisode?.id,
              episodes.first?.id == currentID else { return nil }
        switch index {
        case 0: return "Now Playing"
        case 1: return "Up Next"
        default: return nil
        }
    }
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
