import Foundation
import JimmyKit

/// Actor that exports/imports all data as versioned JSON for backup and restore, through
/// `AppModel`'s `Store` rather than a hand-rolled `DatabaseManager` read/write of the legacy GRDB
/// models.
actor BackupService {
    static let shared = BackupService()

    // MARK: - Backup Format

    struct BackupData: Codable {
        let version: Int = 2
        let createdAt: Date
        let podcasts: [JimmyKit.Podcast]
        let episodes: [JimmyKit.Episode]
        let progress: [JimmyKit.Progress]
        let bookmarks: [JimmyKit.Bookmark]
        let settings: [String: String]
        /// Publisher IDs by episode ID. Nil in backups from 7.3.2 and earlier.
        let episodeGUIDs: [String: String]?
    }

    // MARK: - Export

    func exportBackup() async throws -> URL {
        guard let store = await AppModel.current?.readyStore else { throw AppModelError.storeNotReady }

        let podcasts = try await store.podcasts()
        // The v2 Library backup cannot encode queue-only membership. Do not export orphan
        // references or restore those feeds as subscriptions. Their own local Store is unchanged.
        let podcastIDs = Set(podcasts.map(\.id))
        let episodes = try await store.allEpisodes().filter { episode in
            episode.podcastID.map { podcastIDs.contains($0) } ?? true
        }
        let episodeIDs = Set(episodes.map(\.id))
        let progress = try await store.allProgress().filter { episodeIDs.contains($0.episodeID) }
        let bookmarks = try await store.allBookmarks().filter { episodeIDs.contains($0.episodeID) }

        let backup = BackupData(
            createdAt: Date(),
            podcasts: podcasts,
            episodes: episodes,
            progress: progress,
            bookmarks: bookmarks,
            settings: await BackupSettings.export(from: .standard),
            episodeGUIDs: Dictionary(uniqueKeysWithValues: try await store.episodeGUIDs()
                .filter { episodeIDs.contains($0.key) }.map { ($0.key.uuidString, $0.value) })
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(backup)

        let fileName = "jimmy_backup_\(ISO8601DateFormatter().string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url)

        return url
    }

    // MARK: - Import

    func importBackup(from url: URL) async throws -> (podcasts: Int, episodes: Int) {
        guard let store = await AppModel.current?.readyStore else { throw AppModelError.storeNotReady }

        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(BackupData.self, from: data)

        let guids = (backup.episodeGUIDs ?? [:]).compactMap { id, guid in UUID(uuidString: id).map { ($0, guid) } }
        try await store.restore(
            podcasts: backup.podcasts,
            episodes: backup.episodes,
            progress: backup.progress,
            bookmarks: backup.bookmarks,
            guids: Dictionary(guids, uniquingKeysWith: { first, _ in first })
        )

        await BackupSettings.restore(backup.settings, to: .standard)

        return (podcasts: backup.podcasts.count, episodes: backup.episodes.count)
    }
}
