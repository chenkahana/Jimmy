import OSLog
import SwiftUI

/// A title must really enter the scroll viewport, not just be created by a lazy list.
/// A short dwell avoids clearing badges for titles that only flash by during a fast swipe.
struct EpisodeSeenVisibility: ViewModifier {
    private struct Target: Hashable {
        let episodeID: UUID
        let podcastID: UUID
    }

    let episodeID: UUID
    let podcastID: UUID?
    let enabled: Bool

    @Environment(AppModel.self) private var appModel: AppModel?
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "EpisodeSeen")

    private var target: Target? {
        guard enabled, isVisible, scenePhase == .active, let podcastID else { return nil }
        return Target(episodeID: episodeID, podcastID: podcastID)
    }

    func body(content: Content) -> some View {
        let visibleTarget = target
        return content
            .onScrollVisibilityChange(threshold: 0.5) { isVisible = $0 }
            .onDisappear { isVisible = false }
            .task(id: visibleTarget) {
                guard let visibleTarget else { return }
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    try Task.checkCancellation()
                    guard target == visibleTarget else { return }
                    try await appModel?.readyStore?.markEpisodeSeen(visibleTarget.episodeID, podcastID: visibleTarget.podcastID)
                } catch is CancellationError {
                    // Leaving the viewport, changing rows or going to the background is not seen.
                } catch {
                    Self.logger.error("Could not save episode visibility")
                }
            }
    }
}
