import JimmyKit
import SwiftUI

/// An episode in a list that mixes shows (Library's Episodes, smart playlists). It swipes like a show page's row:
/// queue actions from the leading edge, Mark Played and Download from the trailing edge.
struct LibraryEpisodeRow: View {
    let item: JimmyKit.EpisodeListItem
    let podcast: JimmyKit.Podcast?
    let onOpen: () -> Void

    @Environment(AppModel.self) private var appModel

    var body: some View {
        EpisodeRow(
            style: .library,
            model: EpisodeRowModel(
                item: item,
                showTitle: podcast?.title,
                showArtworkURL: podcast?.artworkURL,
                playback: appModel.playback
            ),
            marksSeenWhenVisible: true,
            onOpen: onOpen,
            trailing: { EmptyView() }
        )
        .swipeActions(edge: .leading) {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                Task { await appModel.playNext(item.id) }
            }
            .tint(JimmyDesign.SwipeTint.playNext)
            addToQueueButton
                .tint(JimmyDesign.SwipeTint.queue)
        }
        .swipeActions(edge: .trailing) {
            playedButton
                .tint(JimmyDesign.SwipeTint.played)
            EpisodeDownloadButton(episode: item.episode)
        }
        .contextMenu {
            Button("Play", systemImage: "play") {
                Task { await appModel.play(item.episode) }
            }
            addToQueueButton
            playedButton
            ShareLinkButtons(target: .episode(item.episode))
        }
    }

    private var addToQueueButton: some View {
        Button("Add to Queue", systemImage: "text.badge.plus") {
            Task { await appModel.enqueue(item.id) }
        }
    }

    private var playedButton: some View {
        let isPlayed = item.progress?.isFinished == true
        return Button(isPlayed ? "Mark Unplayed" : "Mark Played", systemImage: isPlayed ? "circle" : "checkmark.circle") {
            Task {
                if isPlayed { await appModel.markUnplayed(item.id) } else { await appModel.markPlayed(item.id) }
            }
        }
    }
}

extension View {
    /// Keeps `items` current with the rows of `ids`, while they're on screen. The rows on show stay until the new
    /// ones are read. Does nothing while `ids` is nil.
    func episodeItems(for ids: [UUID]?, in items: Binding<[JimmyKit.EpisodeListItem]?>) -> some View {
        modifier(EpisodeItems(ids: ids, items: items))
    }
}

private struct EpisodeItems: ViewModifier {
    let ids: [UUID]?
    @Binding var items: [JimmyKit.EpisodeListItem]?
    @Environment(AppModel.self) private var appModel

    func body(content: Content) -> some View {
        content.task(id: ids) {
            guard let ids, let store = appModel.readyStore else { return }
            do {
                for try await latest in store.observeEpisodes(ids: ids) { items = latest }
            } catch {
                // The observation stopped (e.g. the store closed); the rows just stop updating.
            }
        }
    }
}
