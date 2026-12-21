import Foundation
@testable import JimmyKit

final class FakeQueueSource: QueueSource {
    /// Episodes up next, in the same order and cursor semantics as the store.
    var queue: [Episode] = []
    private(set) var removedIDs: [UUID] = []
    /// When set, `episode(after:)` waits until `releaseLookup()`.
    var holdsLookup = false
    private var heldLookup: CheckedContinuation<Void, Never>?

    func episode(after episodeID: UUID?) async -> Episode? {
        if holdsLookup {
            await withCheckedContinuation { heldLookup = $0 }
        }
        guard let episodeID, let index = queue.firstIndex(where: { $0.id == episodeID }) else { return queue.first }
        let next = queue.index(after: index)
        return next < queue.endIndex ? queue[next] : nil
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
