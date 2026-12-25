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

    /// A Library backup's podcasts are subscriptions. Promote queue-only sources in the
    /// same transaction and reconcile episode/FK IDs where those feeds already have local
    /// explicit Queue retention. The queue itself is never written by restore.
    public func restore(podcasts: [Podcast], episodes: [Episode], progress: [Progress], bookmarks: [Bookmark]) async throws {
        try await pool.write { db in
            var reconciledFeeds: [UUID: URL] = [:]
            var podcastIDAliases: [UUID: UUID] = [:]
            for var podcast in podcasts {
                // The same show can have another ID or address here if its feed has moved.
                if let local = try Self.podcastForFeed(podcast.feedURL, db: db) {
                    podcastIDAliases[podcast.id] = local.id
                    podcast.id = local.id
                    podcast.feedURL = local.feedURL
                }
                let id = podcast.id.uuidString
                // Keep reconciling on later imports, after the first import cleared the source flag.
                if try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM queue_only_sources WHERE podcastID = ?)
                        OR EXISTS(SELECT 1 FROM queue_retained_episodes r
                                  JOIN episodes e ON e.id = r.episodeID WHERE e.podcastID = ?)
                    """, arguments: [id, id]) == true {
                    reconciledFeeds[podcast.id] = podcast.feedURL
                }
                try podcast.save(db)
                // A backup can be older than the last refresh, or hold fewer episodes. Read the feed in full next time.
                try Self.saveValidators(etag: nil, lastModified: nil, fingerprint: nil, for: podcast, db: db)
                if reconciledFeeds[podcast.id] != nil {
                    try db.execute(sql: "DELETE FROM queue_only_sources WHERE podcastID = ?", arguments: [id])
                }
            }

            var episodeIDAliases: [UUID: UUID] = [:]
            for var episode in episodes {
                episode.podcastID = episode.podcastID.map { podcastIDAliases[$0] ?? $0 }
                if let podcastID = episode.podcastID, let feedURL = reconciledFeeds[podcastID] {
                    let backupID = episode.id
                    // Prefer the explicitly retained row, even if another same-feed row is
                    // present. Its identity, local metadata and Queue references remain untouched.
                    if let retainedID = try Self.retainedEpisodeID(for: episode, podcastID: podcastID, db: db) {
                        episodeIDAliases[backupID] = retainedID
                        continue
                    }
                    // A legacy enclosure UUID might already belong to a different feed locally.
                    episode.id = try Self.resolveFeedEpisode(
                        episode, podcastID: podcastID, feedURL: feedURL, preferScopedID: false, db: db
                    ).episode.id
                    if episode.id != backupID { episodeIDAliases[backupID] = episode.id }
                }
                try episode.save(db)
            }
            for var entry in progress {
                entry.episodeID = episodeIDAliases[entry.episodeID] ?? entry.episodeID
                try entry.save(db)
            }
            for var bookmark in bookmarks {
                bookmark.episodeID = episodeIDAliases[bookmark.episodeID] ?? bookmark.episodeID
                try bookmark.save(db)
            }
        }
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
