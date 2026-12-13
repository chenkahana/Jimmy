import Foundation
import JimmyKit
import Observation
import WatchConnectivity

/// The watch's live connection to the phone: the latest `WatchSessionState` (`nil` until one
/// arrives: the context the phone last published, a newer push, or the phone's reply to
/// `requestState()`), whether the phone is currently reachable, and the one place watch screens
/// send `WatchCommand`s from. No polling — `WatchSessionSync` decides, from `WCSessionDelegate`
/// callbacks alone, what to show and when to ask the phone.
@Observable
@MainActor
final class WatchSessionClient: NSObject {
    private var sync = WatchSessionSync()
    var state: WatchSessionState? { sync.state }
    var isReachable: Bool { sync.isReachable }

    override init() {
        super.init()
        activateIfSupported()
    }

    /// Sends `command` to the phone. Best-effort: there's no reply, and nothing queues a command
    /// that fails to send — the next tap tries again.
    func send(_ command: WatchCommand) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let data = try? JSONEncoder().encode(command) else { return }
        WCSession.default.sendMessage(["command": data], replyHandler: nil, errorHandler: nil)
    }

    private func activateIfSupported() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Asks the phone for its current state directly, instead of waiting for the next playback or
    /// queue change. A failed request is retried the next time the phone becomes reachable.
    private func requestState() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        WCSession.default.sendMessage(["request": "state"], replyHandler: { @Sendable [weak self] reply in
            guard let data = reply[WatchSessionState.contextKey] as? Data else { return }
            Task { @MainActor in self?.sync.receive(stateData: data) }
        }, errorHandler: nil)
    }

    private func activated(isReachable: Bool) {
        if sync.activated(isReachable: isReachable, receivedContext: WCSession.default.receivedApplicationContext) {
            requestState()
        }
    }

    private func reachabilityChanged(to isReachable: Bool) {
        if sync.reachabilityChanged(to: isReachable) {
            requestState()
        }
    }
}

extension WatchSessionClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        // Reachability is read here, not after the hop, so queued changes are applied in order.
        let reachable = session.isReachable
        Task { @MainActor in self.activated(isReachable: reachable) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.reachabilityChanged(to: reachable) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[WatchSessionState.contextKey] as? Data else { return }
        Task { @MainActor in self.sync.receive(stateData: data) }
    }
}
