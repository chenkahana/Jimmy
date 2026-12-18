import SwiftUI
import JimmyKit

/// Download, Cancel Download or Remove Download, whichever fits the episode's download now. For swipe actions,
/// context menus and More menus.
struct EpisodeDownloadButton: View {
    let episode: JimmyKit.Episode
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch appModel.downloadState(for: episode.id) {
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
}
