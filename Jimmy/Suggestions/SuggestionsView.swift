import SwiftUI
import JimmyKit

/// "Up next for you" and "new shows like yours" — reached from the Queue screen's toolbar.
/// Ranked on device (`SuggestionsRanker`, in JimmyKit); when Apple's on-device model is available
/// the top 5 of each list get a model-written reason, otherwise every item keeps its plain,
/// signal-based reason and `unavailableNote` explains why.
struct SuggestionsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: SuggestionsViewModel?
    @State private var subscribedFeedURLs: Set<URL> = []
    @State private var subscribingFeedURLs: Set<URL> = []
    /// Episodes added here that the live queue doesn't show yet, so ✓ shows at once and a second
    /// tap can't enqueue again (which would move the episode to the end).
    @State private var pendingQueuedIDs: Set<UUID> = []
    @State private var openedEpisode: OpenedEpisode?
    @Namespace private var namespace
    @ScaledMetric(relativeTo: .body) private var artworkScale: CGFloat = 1

    /// An episode opened from a suggestion, pushed inside the sheet.
    private struct OpenedEpisode: Identifiable, Hashable {
        let id: UUID
        var sourceID: String { "suggestion-episode-\(id.uuidString)" }
    }

    private var showArtworkSide: CGFloat { min(EpisodeRowStyle.library.artworkSide * artworkScale, 88) }

    var body: some View {
        content
            .navigationTitle("Suggestions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(item: $openedEpisode) { opened in
                ResolvedEpisodeDetailView(
                    episodeID: opened.id,
                    cachedEpisode: nil,
                    sourceID: opened.sourceID,
                    namespace: namespace
                )
            }
            // Once the live queue shows an added episode, it alone decides ✓, so a later removal shows.
            .onChange(of: appModel.queueEpisodeIDs) { _, ids in
                pendingQueuedIDs.subtract(ids)
            }
            // Back from an episode: it may have been played or marked played meanwhile.
            .onChange(of: openedEpisode) { _, opened in
                if opened == nil { Task { await viewModel?.refreshProgress() } }
            }
            .task {
                if viewModel == nil {
                    let vm = Self.makeViewModel(appModel: appModel)
                    viewModel = vm
                    await vm.load()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let viewModel, !viewModel.isLoading {
            if viewModel.upNext.isEmpty && viewModel.newShows.isEmpty {
                emptyState(viewModel)
            } else {
                list(viewModel)
            }
        } else {
            placeholderList
        }
    }

    /// Rows shaped like the real ones, redacted, while suggestions are ranked.
    private var placeholderList: some View {
        List {
            Section {
                ForEach(0..<5, id: \.self) { index in
                    EpisodeRow(
                        style: .library,
                        model: EpisodeRowModel(
                            id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)") ?? UUID(),
                            title: "An episode title that runs across two lines",
                            showTitle: "Show name",
                            publishedDate: .now,
                            duration: 2700,
                            isPlayed: true,
                            reason: "Why it's suggested for you"
                        ),
                        onOpen: {},
                        trailing: { Color.clear.frame(width: JimmyDesign.minHit, height: JimmyDesign.minHit) }
                    )
                    .redacted(reason: .placeholder)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading Suggestions")
                    .accessibilityHidden(index != 0)
                }
            } header: {
                sectionHeader("Up Next for You")
            }
        }
        .listStyle(.plain)
        .allowsHitTesting(false)
    }

    private func emptyState(_ viewModel: SuggestionsViewModel) -> some View {
        VStack(spacing: JimmyDesign.Spacing.md) {
            if let note = viewModel.unavailableNote {
                noteLabel(note)
                    .padding()
            }
            ContentUnavailableView {
                JimmyEmptyStateLabel(title: Text("Nothing to Suggest Yet"), systemImage: "sparkles")
            } description: {
                Text("Follow a few shows and start listening — suggestions build up from there.")
                    .font(.jimmy(.subheadline))
            }
        }
    }

    private func noteLabel(_ note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: JimmyDesign.Spacing.sm) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(note)
                .foregroundStyle(JimmyDesign.Palette.mutedText)
        }
        .font(.jimmy(.footnote))
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.jimmy(.title3, weight: .semibold))
            // `Color.primary`, not `.primary`: a list header dims the hierarchical style.
            .foregroundStyle(Color.primary)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }

    private func list(_ viewModel: SuggestionsViewModel) -> some View {
        List {
            if let note = viewModel.unavailableNote {
                noteLabel(note)
                    .listRowSeparator(.hidden)
            }

            if !viewModel.upNext.isEmpty {
                Section {
                    ForEach(viewModel.upNext) { item in
                        if case .episode(let episode, let showTitle) = item.kind {
                            episodeRow(item: item, episode: episode, showTitle: showTitle)
                        }
                    }
                } header: {
                    sectionHeader("Up Next for You")
                }
            }

            if !viewModel.newShows.isEmpty {
                Section {
                    ForEach(viewModel.newShows) { item in
                        if case .show(let show) = item.kind {
                            showRow(show: show, reason: item.reason)
                        }
                    }
                } header: {
                    sectionHeader("New Shows Like Yours")
                }
            }
        }
        .listStyle(.plain)
    }

    // MARK: - Episode rows

    private func episodeRow(item: SuggestionItem, episode: JimmyKit.Episode, showTitle: String) -> some View {
        let podcast = appModel.podcasts.first { $0.id == episode.podcastID }
        var model = EpisodeRowModel(
            item: EpisodeListItem(episode: episode, progress: item.progress),
            showTitle: showTitle,
            showArtworkURL: podcast?.artworkURL,
            playback: appModel.playback
        )
        model.reason = item.reason
        let isQueued = isQueued(episode.id)
        let open = { openedEpisode = OpenedEpisode(id: episode.id) }

        return EpisodeRow(style: .library, model: model, marksSeenWhenVisible: true, onOpen: open) {
            queueButton(episode, isQueued: isQueued)
        }
        .matchedTransitionSource(id: OpenedEpisode(id: episode.id).sourceID, in: namespace)
        .contextMenu {
            Button("Play", systemImage: "play") {
                Task { await appModel.playNow(episode) }
            }
            if !isQueued {
                Button("Add to Queue", systemImage: "text.badge.plus") { addToQueue(episode) }
            }
        }
        .swipeActions(edge: .trailing) {
            if !isQueued {
                Button {
                    addToQueue(episode)
                } label: {
                    Label("Queue", systemImage: "text.badge.plus")
                }
                .tint(JimmyDesign.SwipeTint.queue)
            }
        }
        // Open and Add to Queue are sibling controls for touch; VoiceOver gets one stop per
        // suggestion, which opens it, with Play and Add to Queue as named actions.
        .accessibilityRepresentation {
            Button(model.accessibilityLabel(for: .library), action: open)
                .accessibilityHint("Shows episode details")
                .accessibilityAction(named: "Play") {
                    Task { await appModel.playNow(episode) }
                }
                .accessibilityAction(named: isQueued ? "In Queue" : "Add to Queue") {
                    if !isQueued { addToQueue(episode) }
                }
        }
    }

    private func queueButton(_ episode: JimmyKit.Episode, isQueued: Bool) -> some View {
        Button {
            addToQueue(episode)
        } label: {
            Image(systemName: isQueued ? "checkmark.circle.fill" : "plus.circle.fill")
                .font(.jimmy(.title))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .contentTransition(.symbolEffect(.replace))
                .hitTarget()
        }
        .buttonStyle(.borderless)
        .disabled(isQueued)
        .accessibilityLabel(isQueued ? "In Queue" : "Add to Queue")
    }

    private func addToQueue(_ episode: JimmyKit.Episode) {
        guard !isQueued(episode.id) else { return }
        pendingQueuedIDs.insert(episode.id)
        Task { await appModel.queueEpisode(episode) }
    }

    /// Read from the live queue, so removing an episode elsewhere (its detail page) shows here.
    private func isQueued(_ id: UUID) -> Bool {
        pendingQueuedIDs.contains(id) || appModel.queueEpisodeIDs.contains(id)
    }

    @MainActor
    private static func makeViewModel(appModel: AppModel) -> SuggestionsViewModel {
        let availability = AssistantAvailability.current()
        // The model writes its reasons in English, so in another language the translated plain ones stay.
        guard case .available = availability, Locale.current.language.languageCode == .english else {
            return SuggestionsViewModel(actions: appModel, availability: availability, session: nil)
        }
        let session = FoundationModelsSuggestionsSession()
        return SuggestionsViewModel(actions: appModel, availability: availability, session: session)
    }
}

extension SuggestionsView {
    // MARK: - Show rows

    private func showRow(show: SuggestedShowResult, reason: String) -> some View {
        HStack(alignment: .center, spacing: JimmyDesign.Spacing.md) {
            EpisodeArtwork(episodeArtworkURL: nil, podcastArtworkURL: show.artworkURL, size: showArtworkSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                Text(show.title)
                    .font(.jimmy(.headline))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !show.author.isEmpty {
                    Text(show.author)
                        .font(.jimmy(.footnote))
                        .foregroundStyle(JimmyDesign.Palette.mutedText)
                        .lineLimit(1)
                }
                noteLabel(reason)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            followButton(show)
        }
        .padding(.vertical, JimmyDesign.Spacing.sm)
        .alignmentGuide(.listRowSeparatorLeading) { _ in showArtworkSide + JimmyDesign.Spacing.md }
    }

    @ViewBuilder
    private func followButton(_ show: SuggestedShowResult) -> some View {
        if subscribedFeedURLs.contains(show.feedURL) {
            Label("Following", systemImage: "checkmark")
                .font(.jimmy(.subheadline, weight: .semibold))
                .foregroundStyle(.tint)
                .padding(.horizontal, JimmyDesign.Spacing.md)
                .frame(minHeight: JimmyDesign.minHit)
                .accessibilityLabel("Following \(show.title)")
        } else {
            Button {
                follow(show)
            } label: {
                if subscribingFeedURLs.contains(show.feedURL) {
                    DelayedProgressView()
                        .controlSize(.small)
                } else {
                    Text("Follow")
                        .font(.jimmy(.subheadline, weight: .semibold))
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(subscribingFeedURLs.contains(show.feedURL))
            .accessibilityLabel("Follow \(show.title)")
        }
    }

    private func follow(_ show: SuggestedShowResult) {
        subscribingFeedURLs.insert(show.feedURL)
        Task {
            if (try? await appModel.subscribe(feedURL: show.feedURL)) != nil {
                subscribedFeedURLs.insert(show.feedURL)
            }
            subscribingFeedURLs.remove(show.feedURL)
        }
    }
}

#Preview {
    NavigationStack {
        SuggestionsView()
    }
}
