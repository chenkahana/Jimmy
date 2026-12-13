import Foundation
@testable import JimmyKit

final class FakeProgressStore: ProgressStore {
    var stored: [UUID: JimmyKit.Progress] = [:]
    private(set) var savedProgresses: [JimmyKit.Progress] = []
    private var heldEpisodeIDs: Set<UUID> = []
    private var heldLoads: [UUID: CheckedContinuation<Void, Never>] = [:]

    func loadProgress(for episodeID: UUID) async -> JimmyKit.Progress? {
        if heldEpisodeIDs.contains(episodeID) {
            await withCheckedContinuation { heldLoads[episodeID] = $0 }
        }
        return stored[episodeID]
    }

    func saveProgress(_ progress: JimmyKit.Progress) async {
        savedProgresses.append(progress)
        stored[progress.episodeID] = progress
    }

    /// Makes `loadProgress(for:)` wait on `episodeID` until `releaseLoad(for:)`, so a test can
    /// finish two lookups in the opposite order they started.
    func holdLoads(for episodeID: UUID) {
        heldEpisodeIDs.insert(episodeID)
    }

    func waitUntilHoldingLoad(for episodeID: UUID) async {
        while heldLoads[episodeID] == nil {
            await Task.yield()
        }
    }

    func releaseLoad(for episodeID: UUID) {
        heldEpisodeIDs.remove(episodeID)
        heldLoads.removeValue(forKey: episodeID)?.resume()
    }
}
