import JimmyKit
import SwiftUI

/// Says why an episode didn't play, and offers to try again or go on to the next one in the Queue.
/// An alert, so VoiceOver reads it once by itself and it stays until it is answered.
struct PlaybackFailureAlert: ViewModifier {
    @Environment(AppModel.self) private var appModel
    /// Off while something covers this screen, which the alert would close. Now Playing shows its own.
    var isEnabled = true

    func body(content: Content) -> some View {
        let failure = isEnabled ? appModel.playback?.failure : nil
        content.alert(
            Text("Couldn't Play “\(appModel.playback?.currentEpisode?.title ?? "")”"),
            isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { appModel.playback?.dismissFailure() } }
            ),
            presenting: failure
        ) { failure in
            // In a task, so closing this alert can't clear a new failure that Play reports at once.
            Button("Try Again") {
                Task { appModel.playback?.play() }
            }
            if appModel.nextPlayableInQueue(after: failure.episodeID) != nil {
                Button(LocalizedStringResource("playbackFailure.playNext", defaultValue: "Play Next",
                                               comment: "Skips the episode that failed and plays the next one in the Queue")) {
                    Task { await appModel.playNextInQueue(afterFailureOf: failure.episodeID) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { failure in
            Text(failure.reason.message)
        }
    }
}

extension PlaybackFailure.Reason {
    var message: LocalizedStringKey {
        switch self {
        case .offline: "You're offline. Connect to the internet, then try again."
        case .notAvailable: "This episode's audio isn't available right now."
        case .other: "Something went wrong while loading the audio. Check your connection, then try again."
        }
    }
}
