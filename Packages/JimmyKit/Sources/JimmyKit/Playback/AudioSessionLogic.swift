import Foundation

/// Audio-session events and route-change policy, independent of real audio hardware.
/// Playback decides whether an interruption may resume the current episode.
public nonisolated enum AudioSessionLogic {
    public enum InterruptionEvent: Sendable, Equatable {
        /// Audio was interrupted (phone call, alarm, another app's audio, etc).
        case began
        /// The interruption ended; `shouldResume` reflects the system's `.shouldResume` option.
        case ended(shouldResume: Bool)
    }

    public enum RouteChangeEvent: Sendable, Equatable {
        /// The active output device disappeared (e.g. headphones unplugged).
        case oldDeviceUnavailable
        /// Any other route change (new device available, category change, override, etc).
        case other
    }

    public enum Action: Sendable, Equatable {
        case pause
        case none
    }

    /// What to do in response to a route change.
    public static func action(for event: RouteChangeEvent) -> Action {
        switch event {
        case .oldDeviceUnavailable:
            return .pause
        case .other:
            return .none
        }
    }
}
