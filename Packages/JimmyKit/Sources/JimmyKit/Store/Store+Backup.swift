import Foundation
import GRDB

/// Whole-library reads and writes for `BackupService`'s full export/restore — the only place that
/// needs every row rather than one podcast's or one episode's worth.
nonisolated extension Store {
    public func allEpisodes() async throws -> [Episode] {
        try await pool.read { db in try Episode.fetchAll(db) }
    }

    public func allBookmarks() async throws -> [Bookmark] {
        try await pool.read { db in try Bookmark.fetchAll(db) }
    }

    /// Publisher IDs by episode, which let a restore recognize an episode whose audio address changed.
    public func episodeGUIDs() async throws -> [UUID: String] {
        try await pool.read { db in
            var guids: [UUID: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, feedGUID FROM episodes WHERE feedGUID IS NOT NULL") {
                guids[try StoredUUID.decode(row["id"], column: "episodes.id")] = row["feedGUID"]
            }
            return guids
        }
    }

    /// A Library backup's podcasts are subscriptions. Promote queue-only sources in the
    /// same transaction and reconcile episode/FK IDs where those feeds already have local
    /// explicit Queue retention. The queue itself is never written by restore. An episode of a show that
    /// is on this device already is matched like one from its feed. Backups from 7.3.2 have no `guids`.
    public func restore(
        podcasts: [Podcast], episodes: [Episode], progress: [Progress], bookmarks: [Bookmark], guids: [UUID: String] = [:]
    ) async throws {
        try await pool.write { db in
            var localShows: [UUID: Podcast] = [:]
            var reconciledShows = Set<UUID>()
            var podcastIDAliases: [UUID: UUID] = [:]
            for var podcast in podcasts {
                // The same show can have another ID or address here if its feed has moved.
                if let local = try Self.podcastForFeed(podcast.feedURL, db: db) {
                    podcastIDAliases[podcast.id] = local.id
                    podcast.id = local.id
                    podcast.feedURL = local.feedURL
                    localShows[podcast.id] = podcast
                } else if var local = try Podcast.fetchOne(db, key: podcast.id.uuidString) {
                    // The backup is from after a move that this device hasn't made yet.
                    _ = try Self.moveFeed(of: &local, to: podcast.feedURL, db: db)
                    localShows[podcast.id] = podcast
                }
                let id = podcast.id.uuidString
                // Keep reconciling on later imports, after the first import cleared the source flag.
                if try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM queue_only_sources WHERE podcastID = ?)
                        OR EXISTS(SELECT 1 FROM queue_retained_episodes r
                                  JOIN episodes e ON e.id = r.episodeID WHERE e.podcastID = ?)
                    """, arguments: [id, id]) == true {
                    reconciledShows.insert(podcast.id)
                }
                try podcast.save(db)
                // A backup can be older than the last refresh, or hold fewer episodes. Read the feed in full next time.
                try Self.saveValidators(etag: nil, lastModified: nil, fingerprint: nil, for: podcast, db: db)
                if reconciledShows.contains(podcast.id) {
                    try db.execute(sql: "DELETE FROM queue_only_sources WHERE podcastID = ?", arguments: [id])
                }
            }

            var episodeIDAliases: [UUID: UUID] = [:]
            var episodesByShow: [UUID: [ListedEpisode]] = [:]
            for var episode in episodes {
                episode.podcastID = episode.podcastID.map { podcastIDAliases[$0] ?? $0 }
                let item = ListedEpisode(episode: episode, guid: guids[episode.id])
                if let podcastID = episode.podcastID, localShows[podcastID] != nil {
                    episodesByShow[podcastID, default: []].append(item)
                } else {
                    try Self.saveRestored(item, as: episode.id, db: db)
                }
            }
            for (podcastID, items) in episodesByShow {
                guard let show = localShows[podcastID] else { continue }
                var remaining: [ListedEpisode] = []
                for item in items {
                    // Prefer the explicitly retained row, even if another same-feed row is
                    // present. Its identity, local metadata and Queue references remain untouched.
                    if reconciledShows.contains(podcastID),
                       let retainedID = try Self.retainedEpisodeID(for: item.episode, podcastID: podcastID, db: db) {
                        episodeIDAliases[item.episode.id] = retainedID
                    } else {
                        remaining.append(item)
                    }
                }
                let aliases = try Self.restore(EpisodeList(remaining), into: show, db: db)
                episodeIDAliases.merge(aliases) { _, new in new }
            }
            for var entry in progress {
                entry.episodeID = episodeIDAliases[entry.episodeID] ?? entry.episodeID
                // Listened to since the backup, maybe on another device. An older place would go to all of them.
                if let syncedAt = try Int64.fetchOne(db, sql: "SELECT changedAt FROM sync_positions WHERE episodeID = ?",
                                                     arguments: [entry.episodeID.uuidString]),
                   Double(syncedAt) / 1000 > entry.updatedAt.timeIntervalSince1970 { continue }
                try entry.save(db)
            }
            for var bookmark in bookmarks {
                bookmark.episodeID = episodeIDAliases[bookmark.episodeID] ?? bookmark.episodeID
                try bookmark.save(db)
            }
        }
    }

    /// Saves a backup's episodes of a show that is on this device.
    /// - Returns: The local ID of each episode that has another one in the backup.
    private static func restore(_ list: EpisodeList, into show: Podcast, db: Database) throws -> [UUID: UUID] {
        let localIDs = Set(try String.fetchAll(db, sql: "SELECT id FROM episodes WHERE podcastID = ?",
                                               arguments: [show.id.uuidString]).compactMap { UUID(uuidString: $0) })
        // An episode with the same ID is the same one, so no other may take its row.
        var claimed = localIDs.intersection(list.items.map(\.episode.id))
        let renamed = try episodesMissing(from: list, podcastID: show.id, ignoresOtherGUIDs: true, db: db)
        var aliases: [UUID: UUID] = [:]
        for item in list.items {
            let backupID = item.episode.id
            if localIDs.contains(backupID) {
                try saveRestored(item, as: backupID, db: db)
                continue
            }
            var localID: UUID?
            switch try storedEpisode(for: item, in: list, podcast: show, db: db) {
            case .same(let id, _), .otherAtSameAddress(let id): localID = id
            case .none: localID = TitleAndDate(item.episode).flatMap { renamed[$0] }
            }
            if let id = localID, !claimed.insert(id).inserted { localID = nil }
            guard let id = try localID ?? unusedEpisodeID(for: item, feedURL: show.feedURL, db: db) else { continue }
            claimed.insert(id)
            try saveRestored(item, as: id, db: db)
            if id != backupID { aliases[backupID] = id }
        }
        return aliases
    }

    private static func saveRestored(_ item: ListedEpisode, as id: UUID, db: Database) throws {
        var episode = item.episode
        // Found under another ID, because its audio address changed. The address on this device came from the feed.
        if id != episode.id, let local = try Episode.fetchOne(db, key: id.uuidString) {
            episode.audioURL = local.audioURL ?? episode.audioURL
        }
        episode.id = id
        try episode.save(db)
        try rememberFeedGUID(item.guid, for: id, replacing: false, db: db)
    }

    private static func retainedEpisodeID(for episode: Episode, podcastID: UUID, db: Database) throws -> UUID? {
        let backupID = episode.id.uuidString
        let enclosure = episode.audioURL?.absoluteString
        let id = try String.fetchOne(db, sql: """
            SELECT e.id FROM episodes e JOIN queue_retained_episodes r ON r.episodeID = e.id
            WHERE e.podcastID = ? AND (e.id = ? OR (e.audioURL IS NOT NULL AND e.audioURL = ?))
            ORDER BY (e.id = ?) DESC, e.id LIMIT 1
            """, arguments: [podcastID.uuidString, backupID, enclosure, backupID])
        guard let id else { return nil }
        guard let uuid = UUID(uuidString: id) else { throw StoreError.badID(column: "episodes.id") }
        return uuid
    }
}
