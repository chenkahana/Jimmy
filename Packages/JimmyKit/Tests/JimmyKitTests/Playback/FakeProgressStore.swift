import Foundation
@testable import JimmyKit

final class FakeProgressStore: ProgressStore {
    var stored: [UUID: JimmyKit.Progress] = [:]
    private(set) var savedProgresses: [JimmyKit.Progress] = []
    private var heldEpisodeIDs: Set<UUID> = []
    private var heldLoads: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var holdsSaves = false
    /// When set, `saveProgress` drops the save, as the store does when a write fails.
    var dropsSaves = false
    private var heldSaves: [CheckedContinuation<Void, Never>] = []

    func loadProgress(for episodeID: UUID) async -> JimmyKit.Progress? {
        if heldEpisodeIDs.contains(episodeID) {
            await withCheckedContinuation { heldLoads[episodeID] = $0 }
        }
        return stored[episodeID]
    }

    func saveProgress(_ progress: JimmyKit.Progress) async {
        if holdsSaves {
            await withCheckedContinuation { heldSaves.append($0) }
        }
        if dropsSaves { return }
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

    /// Makes `saveProgress` wait until `releaseSaves()`, so a test can read progress or act
    /// while saves are still on their way.
    func holdSaves() {
        holdsSaves = true
    }

    func waitUntilHoldingSaves(_ count: Int = 1) async {
        while heldSaves.count < count {
            await Task.yield()
        }
    }

    /// Lets the held saves finish, in the order they started.
    func releaseSaves() {
        holdsSaves = false
        let saves = heldSaves
        heldSaves = []
        saves.forEach { $0.resume() }
    }
}
