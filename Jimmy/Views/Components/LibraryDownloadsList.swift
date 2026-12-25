import JimmyKit
import SwiftUI

/// Library's Downloads segment: what's downloading (with progress), what failed, what's on this iPhone, and how much
/// space it takes. Files stay on the device; nothing here talks to a server except a retried download.
struct LibraryDownloadsList: View {
    let items: [JimmyKit.EpisodeListItem]
    let podcasts: [JimmyKit.Podcast]
    let onOpen: (JimmyKit.EpisodeListItem) -> Void

    @Environment(AppModel.self) private var appModel
    @State private var bytesOnDevice: Int64?

    /// Rows of Library's `List`, so they swipe.
    var body: some View {
        section("Downloading", inProgress)
        section("Couldn't Download", failed)
        section("On This iPhone", done)
        if !done.isEmpty {
            Group {
                if let bytesOnDevice {
                    Text("^[\(done.count) episode](inflect: true) · \(bytesOnDevice.formatted(.byteCount(style: .file))) on this iPhone")
                } else {
                    Text("^[\(done.count) episode](inflect: true) on this iPhone")
                }
            }
            .font(.jimmy(.footnote))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .listRowSeparator(.hidden)
            .task(id: done.map(\.id)) { await measure() }
        }
    }

    // MARK: - Groups

    private func state(_ item: JimmyKit.EpisodeListItem) -> JimmyKit.DownloadState? {
        appModel.downloadState(for: item.id)
    }

    private var inProgress: [JimmyKit.EpisodeListItem] {
        items.filter { [.queued, .downloading].contains(state($0)) }
    }

    private var failed: [JimmyKit.EpisodeListItem] {
        items.filter { state($0) == .failed }
    }

    private var done: [JimmyKit.EpisodeListItem] {
        items.filter { state($0) == .done }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [JimmyKit.EpisodeListItem]) -> some View {
        if !rows.isEmpty {
            Text(title)
                .font(.jimmy(.headline))
                .padding(.top, JimmyDesign.Spacing.sm)
                .accessibilityAddTraits(.isHeader)
                .listRowSeparator(.hidden)
            ForEach(rows) { item in
                let state = state(item)
                DownloadRow(
                    item: item,
                    podcast: podcast(of: item),
                    state: state,
                    progress: appModel.downloads?.progress[item.id] ?? 0,
                    onOpen: onOpen
                )
                // A new row when the state changes, so its swipe actions never outlive the state they were made for.
                .id("\(item.id)-\(String(describing: state))")
            }
        }
    }

    private func podcast(of item: JimmyKit.EpisodeListItem) -> JimmyKit.Podcast? {
        podcasts.first { $0.id == item.episode.podcastID }
    }

    /// Sums the finished files' sizes off the main actor.
    private func measure() async {
        let urls = done.compactMap { appModel.downloads?.fileURL(for: $0.id) }
        bytesOnDevice = await Task.detached(priority: .utility) {
            urls.reduce(Int64(0)) { total, url in
                let size = (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0
                return total + Int64(size)
            }
        }.value
    }
}

private struct DownloadRow: View {
    let item: JimmyKit.EpisodeListItem
    let podcast: JimmyKit.Podcast?
    let state: JimmyKit.DownloadState?
    let progress: Double
    let onOpen: (JimmyKit.EpisodeListItem) -> Void

    @Environment(AppModel.self) private var appModel

    var body: some View {
        HStack(spacing: JimmyDesign.Spacing.sm) {
            episodeButton
            if state == .queued || state == .downloading {
                // Keep Cancel out of the episode-opening button and independent of the
                // context menu's interaction while the download progress is updating.
                Button(action: cancelDownload) {
                    Image(systemName: "xmark.circle")
                        .font(.jimmy(.title3))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Cancel Download")
            }
        }
    }

    private var episodeButton: some View {
        Button { onOpen(item) } label: {
            HStack(alignment: .top, spacing: JimmyDesign.Spacing.md) {
                EpisodeArtwork(
                    episodeArtworkURL: item.episode.artworkURL,
                    podcastArtworkURL: podcast?.artworkURL,
                    size: 56
                )
                VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                    Text(item.episode.title)
                        .font(.jimmy(.body, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(details)
                        .font(.jimmy(.footnote))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if state == .queued || state == .downloading {
                        ProgressView(value: progress)
                            .tint(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the episode")
        .swipeActions(edge: .leading) {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                Task { await appModel.playNext(item.episode.id) }
            }
            .tint(JimmyDesign.SwipeTint.playNext)
            Button("Add to Queue", systemImage: "text.badge.plus") {
                Task { await appModel.enqueue(item.episode.id) }
            }
            .tint(JimmyDesign.SwipeTint.queue)
        }
        // No full swipe: Remove Download deletes the file with no undo.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            actions
            playedButton
        }
        .contextMenu {
            Button("Play", systemImage: "play") {
                Task { await appModel.play(item.episode) }
            }
            ShareLinkButtons(target: .episode(item.episode))
            actions
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch state {
        case .queued, .downloading:
            Button("Cancel Download", systemImage: "xmark.circle", role: .destructive, action: cancelDownload)
        case .failed:
            Button("Try Again", systemImage: "arrow.clockwise") { appModel.download(item.episode) }
                .tint(JimmyDesign.SwipeTint.download)
            Button("Remove", systemImage: "trash", role: .destructive) { appModel.deleteDownload(item.id) }
        case .done:
            Button("Remove Download", systemImage: "trash", role: .destructive) {
                appModel.deleteDownload(item.id)
            }
        case nil:
            EmptyView()
        }
    }

    private var playedButton: some View {
        let played = item.asLegacyEpisode().status.contains(.played)
        return Button(played ? "Mark Unplayed" : "Mark Played", systemImage: played ? "circle" : "checkmark.circle") {
            Task {
                if played { await appModel.markUnplayed(item.id) } else { await appModel.markPlayed(item.id) }
            }
        }
        .tint(JimmyDesign.SwipeTint.played)
    }

    private func cancelDownload() {
        appModel.cancelDownload(item.id)
    }

    /// "Show · 42 min", with the download's progress or the reason it failed in place of the length.
    private var details: String {
        var parts: [String] = []
        if let title = podcast?.title, !title.isEmpty { parts.append(title) }
        switch state {
        case .queued: parts.append("Waiting")
        case .downloading:
            parts.append(progress.formatted(.percent.precision(.fractionLength(0))))
        case .failed:
            if let reason = appModel.downloadFailureMessage(for: item.id) { parts.append(reason) }
        default:
            if let duration = item.progress?.duration ?? item.episode.duration, duration > 0 {
                parts.append(QueueTimeFormat.duration(duration))
            }
        }
        return parts.joined(separator: " · ")
    }
}
