import Foundation

/// One shared refresh pipeline for foreground, manual, app-refresh and processing requests.
/// State changes are on the main actor; feed fetching and parsing run in JimmyKit's worker pool.
@MainActor
final class FeedRefreshGate {
    enum Scope: Equatable {
        case library
        case show(UUID)

        func covers(_ other: Self) -> Bool { self == .library || self == other }
    }

    private var active: Scope?
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    var waitingCount: Int { waiters.count }

    /// `true` owns the next pass. `false` means the request is canceled or a completed
    /// pass already covered it. A covered waiter retries if the owner was canceled.
    func claim(_ scope: Scope) async -> Bool {
        while let owner = active {
            let id = UUID()
            let completed = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled { continuation.resume(returning: false) }
                    else { waiters[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.waiters.removeValue(forKey: id)?.resume(returning: false)
                }
            }
            guard !Task.isCancelled else { return false }
            if completed && owner.covers(scope) { return false }
        }
        guard !Task.isCancelled else { return false }
        active = scope
        return true
    }

    func finish(completed: Bool) {
        active = nil
        let waiting = waiters.values
        waiters.removeAll()
        for waiter in waiting { waiter.resume(returning: completed) }
    }
}
