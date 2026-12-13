import Foundation
@testable import JimmyKit

final class FakeQueueSource: QueueSource {
    /// Episodes up next, in order. `episode(after:)` always returns `queue.first`.
    var queue: [Episode] = []
    private(set) var removedIDs: [UUID] = []
    /// When set, `episode(after:)` waits until `releaseLookup()`.
    var holdsLookup = false
    private var heldLookup: CheckedContinuation<Void, Never>?

    func episode(after episodeID: UUID?) async -> Episode? {
        if holdsLookup {
            await withCheckedContinuation { heldLookup = $0 }
        }
        return queue.first
    }

    func waitUntilHoldingLookup() async {
        while heldLookup == nil {
            await Task.yield()
        }
    }

    func releaseLookup() {
        holdsLookup = false
        heldLookup?.resume()
        heldLookup = nil
    }

    func removeFinished(_ episodeID: UUID) async {
        removedIDs.append(episodeID)
        queue.removeAll { $0.id == episodeID }
    }
}
