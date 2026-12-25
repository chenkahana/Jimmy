#if os(iOS)
import Foundation
import AVFoundation
import OSLog

/// Configures the audio session for spoken-word playback and translates `AVAudioSession`
/// notifications into `AudioSessionLogic` events, applying the resulting action to a `Playback`.
/// The decision logic itself lives in `AudioSessionLogic`, which has no `AVAudioSession`
/// dependency and is tested directly.
public final class AudioSessionController {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "AudioSession")
    private weak var playback: Playback?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?
    private var hasActivatedForPlayback = false

    public init(playback: Playback) {
        self.playback = playback
        playback.activateAudioSessionForPlayback = { [weak self] in
            self?.activateForPlayback() ?? false
        }
        observe()
    }

    isolated deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        if let mediaServicesResetObserver {
            NotificationCenter.default.removeObserver(mediaServicesResetObserver)
        }
    }

    /// Leave the shared session inactive while opening or restoring a paused episode. Activate
    /// synchronously just before playback, for the same spoken-audio policy on every route.
    private func activateForPlayback() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            hasActivatedForPlayback = true
            return true
        } catch {
            Self.logger.error("Could not activate playback audio: \(error.localizedDescription)")
            return false
        }
    }

    private func observe() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let event = Self.interruptionEvent(from: notification) else { return }
            let action = AudioSessionLogic.action(for: event)
            Task { @MainActor [weak self] in
                await self?.apply(action)
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let event = Self.routeChangeEvent(from: notification)
            let action = AudioSessionLogic.action(for: event)
            Task { @MainActor [weak self] in
                await self?.apply(action)
            }
        }

        mediaServicesResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // The session lost its category and activation too; the next Play sets both again.
                self?.hasActivatedForPlayback = false
                await self?.playback?.recoverFromMediaServicesReset()
            }
        }
    }

    private func apply(_ action: AudioSessionLogic.Action) async {
        switch action {
        case .pause: await playback?.pause()
        case .resume:
            guard hasActivatedForPlayback else { return }
            playback?.resumeAfterInterruption()
        case .none: break
        }
    }

    /// Parses an `AVAudioSession.interruptionNotification` into a pure `AudioSessionLogic` event.
    /// `nonisolated` and side-effect free so it can run directly on the notification's delivery
    /// thread, before hopping to the main actor to apply the result.
    nonisolated static func interruptionEvent(from notification: Notification) -> AudioSessionLogic.InterruptionEvent? {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return nil
        }
        switch type {
        case .began:
            return .began
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            return .ended(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }

    /// Parses an `AVAudioSession.routeChangeNotification` into a pure `AudioSessionLogic` event.
    nonisolated static func routeChangeEvent(from notification: Notification) -> AudioSessionLogic.RouteChangeEvent {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
              reason == .oldDeviceUnavailable else {
            return .other
        }
        return .oldDeviceUnavailable
    }
}
#endif
