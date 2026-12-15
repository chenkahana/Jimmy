import OSLog
import SwiftUI

/// A title must really enter the scroll viewport, not just be created by a lazy list.
/// A short dwell avoids clearing badges for titles that only flash by during a fast swipe.
struct EpisodeSeenVisibility: ViewModifier {
    let episodeID: UUID
    let enabled: Bool

    @Environment(AppModel.self) private var appModel: AppModel?
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "EpisodeSeen")

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.5) { isVisible = $0 }
            .onDisappear { isVisible = false }
            .task(id: enabled && isVisible && scenePhase == .active ? episodeID : nil) {
                guard enabled, isVisible, scenePhase == .active else { return }
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    try Task.checkCancellation()
                    guard enabled, isVisible, scenePhase == .active else { return }
                    try await appModel?.readyStore?.markEpisodeSeen(episodeID)
                } catch is CancellationError {
                    // Leaving the viewport, changing rows or going to the background is not seen.
                } catch {
                    Self.logger.error("Could not save episode visibility")
                }
            }
    }
}
