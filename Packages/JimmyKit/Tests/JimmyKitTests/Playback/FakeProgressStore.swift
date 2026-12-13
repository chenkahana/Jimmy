import Foundation
@testable import JimmyKit

final class FakeProgressStore: ProgressStore {
    var stored: [UUID: JimmyKit.Progress] = [:]
    private(set) var savedProgresses: [JimmyKit.Progress] = []
    private var heldEpisodeIDs: Set<UUID> = []
    private var heldLoads: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var holdsSaves = false
    private var heldSave: CheckedContinuation<Void, Never>?

    func loadProgress(for episodeID: UUID) async -> JimmyKit.Progress? {
        if heldEpisodeIDs.contains(episodeID) {
            await withCheckedContinuation { heldLoads[episodeID] = $0 }
        }
        return stored[episodeID]
    }

    func saveProgress(_ progress: JimmyKit.Progress) async {
        if holdsSaves {
            await withCheckedContinuation { heldSave = $0 }
        }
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

    /// Makes the next `saveProgress` wait until `releaseSave()`, so a test can read progress
    /// while a save is still on its way.
    func holdSaves() {
        holdsSaves = true
    }

    func waitUntilHoldingSave() async {
        while heldSave == nil {
            await Task.yield()
        }
    }

    func releaseSave() {
        holdsSaves = false
        heldSave?.resume()
        heldSave = nil
    }
}
