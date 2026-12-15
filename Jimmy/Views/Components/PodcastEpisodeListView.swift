import SwiftUI
import JimmyKit

/// The episode rows of `PodcastDetailView`, inside its `List`. `items` is `podcastID`'s episodes, joined
/// with progress, queue membership and download state, as `AppModel`'s `Store` publishes them; `nil`
/// while the first batch loads.
struct PodcastEpisodeListView: View {
    @Environment(AppModel.self) private var appModel
    let items: [EpisodeListItem]?
    let podcastTitle: String
    let podcastArtworkURL: URL?
    let filterOption: PodcastDetailViewModel.EpisodeFilter
    let sortOrder: PodcastDetailViewModel.EpisodeSortOrder
    let onEpisodeTap: (EpisodeWithPlaybackState) -> Void

    var body: some View {
        if let items {
            let visible = filteredAndSorted(items)
            if visible.isEmpty {
                JimmyUnavailableView(
                    items.isEmpty ? "No Episodes" : "No \(filterOption.rawValue) Episodes",
                    systemImage: "list.bullet",
                    description: items.isEmpty ? Text("Episodes appear here when the show publishes them.") : nil
                )
                .listRowSeparator(.hidden)
            } else {
                ForEach(visible) { item in
                    row(item)
                }
            }
        } else {
            EpisodePlaceholderRows()
        }
    }

    private func row(_ item: EpisodeListItem) -> some View {
        let legacyEpisode = item.asLegacyEpisode()
        let isFinished = item.progress?.isFinished ?? false
        let downloadState = appModel.downloadState(for: item.episode.id)
        let toggleFinished: () -> Void = {
            _ = Task {
                if isFinished {
                    await appModel.markUnplayed(item.episode.id)
                } else {
                    await appModel.markPlayed(item.episode.id)
                }
            }
        }

        return EpisodeRow(
            style: .show,
            model: EpisodeRowModel(
                item: item,
                showTitle: podcastTitle,
                showArtworkURL: podcastArtworkURL,
                playback: appModel.playback
            ),
            onPlayedTap: isFinished ? toggleFinished : nil,
            marksSeenWhenVisible: true,
            onOpen: {
                onEpisodeTap(EpisodeWithPlaybackState(
                    episode: legacyEpisode,
                    playbackState: PlaybackState(
                        episodeID: item.episode.id,
                        position: item.progress?.position ?? 0,
                        finished: isFinished,
                        updatedAt: Date()
                    )
                ))
            },
            trailing: {
                EpisodeMoreMenu {
                    actions(item, legacyEpisode: legacyEpisode, isFinished: isFinished,
                            downloadState: downloadState, toggleFinished: toggleFinished)
                }
            }
        )
        .swipeActions(edge: .leading) {
            queueButtons(item.episode)
        }
        .swipeActions(edge: .trailing) {
            Button(isFinished ? "Mark Unplayed" : "Mark Played",
                   systemImage: isFinished ? "circle" : "checkmark.circle", action: toggleFinished)
                .tint(JimmyDesign.SwipeTint.played)
            downloadButton(item.episode, state: downloadState)
        }
        .contextMenu {
            actions(item, legacyEpisode: legacyEpisode, isFinished: isFinished,
                    downloadState: downloadState, toggleFinished: toggleFinished)
        }
    }

    /// The row's commands, shared by its More menu and its context menu.
    @ViewBuilder
    private func actions(
        _ item: EpisodeListItem,
        legacyEpisode: Jimmy.Episode,
        isFinished: Bool,
        downloadState: JimmyKit.DownloadState?,
        toggleFinished: @escaping () -> Void
    ) -> some View {
        Button("Play", systemImage: "play") {
            Task { await appModel.play(item.episode) }
        }
        queueButtons(item.episode)
        Button(isFinished ? "Mark Unplayed" : "Mark Played",
               systemImage: isFinished ? "circle" : "checkmark.circle") {
            toggleFinished()
        }
        downloadButton(item.episode, state: downloadState)
        if let audioURL = legacyEpisode.audioURL {
            ShareLink(item: audioURL)
        }
    }

    @ViewBuilder
    private func queueButtons(_ episode: JimmyKit.Episode) -> some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            Task { await appModel.playNext(episode.id) }
        }
        .tint(JimmyDesign.SwipeTint.playNext)
        Button("Add to Queue", systemImage: "text.badge.plus") {
            Task { await appModel.enqueue(episode.id) }
        }
        .tint(JimmyDesign.SwipeTint.queue)
    }

    @ViewBuilder
    private func downloadButton(_ episode: JimmyKit.Episode, state: JimmyKit.DownloadState?) -> some View {
        switch state {
        case nil, .failed:
            Button("Download", systemImage: "arrow.down.circle") { appModel.download(episode) }
                .tint(JimmyDesign.SwipeTint.download)
        case .queued, .downloading:
            Button("Cancel Download", systemImage: "xmark.circle") { appModel.cancelDownload(episode.id) }
                .tint(JimmyDesign.SwipeTint.download)
        case .done:
            Button("Remove Download", systemImage: "trash", role: .destructive) { appModel.deleteDownload(episode.id) }
        }
    }

    // MARK: - Data processing

    private func filteredAndSorted(_ items: [EpisodeListItem]) -> [EpisodeListItem] {
        var filtered = items

        switch filterOption {
        case .all:
            break
        case .unplayed:
            filtered = filtered.filter { !($0.progress?.isFinished ?? false) }
        case .played:
            filtered = filtered.filter { $0.progress?.isFinished ?? false }
        case .downloaded:
            filtered = filtered.filter { appModel.isDownloaded($0.episode.id) }
        }

        switch sortOrder {
        case .newestFirst:
            filtered.sort { ($0.episode.publishedDate ?? .distantPast) > ($1.episode.publishedDate ?? .distantPast) }
        case .oldestFirst:
            filtered.sort { ($0.episode.publishedDate ?? .distantPast) < ($1.episode.publishedDate ?? .distantPast) }
        case .titleAZ:
            filtered.sort { $0.episode.title < $1.episode.title }
        case .titleZA:
            filtered.sort { $0.episode.title > $1.episode.title }
        }

        return filtered
    }
}
