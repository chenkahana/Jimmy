import Foundation
import Synchronization
@testable import JimmyKit

/// An in-memory `DownloadRecords` for tests. A `Mutex`-guarded class rather than an actor:
/// the actor form trips a compiler error on the `nonisolated` protocol conformance.
final class FakeDownloadRecords: DownloadRecords {
    private let storage: Mutex<[UUID: Download]>
    private let goneFromLibrary: Result<Set<UUID>, any Error>

    /// - Parameter goneFromLibrary: the episodes the library is sure it no longer has, or the error
    ///   reading it throws.
    init(_ initial: [Download] = [], goneFromLibrary: Result<Set<UUID>, any Error> = .success([])) {
        storage = Mutex(Dictionary(uniqueKeysWithValues: initial.map { ($0.episodeID, $0) }))
        self.goneFromLibrary = goneFromLibrary
    }

    func loadDownloads() async throws -> [Download] {
        storage.withLock { Array($0.values) }
    }

    private struct NoSuchEpisode: Error {}

    /// Refuses a missing episode's record, as the real store's foreign key does.
    func saveDownload(_ download: Download) async throws {
        if case .success(let gone) = goneFromLibrary, gone.contains(download.episodeID) { throw NoSuchEpisode() }
        storage.withLock { $0[download.episodeID] = download }
    }

    func deleteDownload(_ episodeID: UUID) async throws {
        _ = storage.withLock { $0.removeValue(forKey: episodeID) }
    }

    func episodesGoneFromLibrary(among episodeIDs: Set<UUID>) async throws -> Set<UUID> {
        try goneFromLibrary.get().intersection(episodeIDs)
    }

    func record(for episodeID: UUID) async -> Download? {
        storage.withLock { $0[episodeID] }
    }

    func all() async -> [Download] {
        storage.withLock { Array($0.values) }
    }
}
