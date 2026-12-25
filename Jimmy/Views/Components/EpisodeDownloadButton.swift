import SwiftUI
import JimmyKit

/// Download, Cancel Download or Remove Download, whichever fits the episode's download now. For swipe actions,
/// context menus and More menus.
struct EpisodeDownloadButton: View {
    let episode: JimmyKit.Episode
    /// Menus have room for a second line saying why the last download failed; swipe actions don't.
    var showsFailureReason = false
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch appModel.downloadState(for: episode.id) {
        case .failed where showsFailureReason:
            Button { appModel.download(episode) } label: {
                Text("Try Download Again")
                if let reason = appModel.downloadFailureMessage(for: episode.id) { Text(reason) }
                Image(systemName: "arrow.clockwise")
            }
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
