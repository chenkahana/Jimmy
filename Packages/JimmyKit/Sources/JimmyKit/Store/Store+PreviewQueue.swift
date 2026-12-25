import Foundation
import GRDB

public nonisolated enum PreviewQueueError: Error, Sendable {
    case missingAudio
    case identityCollision
}

public nonisolated enum PreviewQueueResult: Equatable, Sendable {
    case appended(UUID)
    case alreadyQueued(UUID)
}

nonisolated extension Store {
    /// Local, atomic append from a preview. Once committed, Queue and Playback can read ordinary
    /// episode rows; no subscription, network work or playback request is part of this operation.
    /// `guid` is the episode's publisher ID, if no other episode in the previewed feed has it.
    public func appendPreviewEpisode(
        _ episode: Episode, from source: Podcast, guid: String? = nil
    ) async throws -> PreviewQueueResult {
        guard episode.audioURL != nil else { throw PreviewQueueError.missingAudio }
        let feedURL = FeedURLNormalizer.fetchableURL(for: source.feedURL)
        return try await pool.write { db in
            let existing = try Self.podcastForFeed(feedURL, db: db)
            let podcastID = existing?.id ?? FeedIDs.generatePodcastID(from: feedURL)
            if existing == nil {
                var retained = source
                retained.id = podcastID
                retained.feedURL = feedURL
                retained.autoAddToQueue = false
                retained.notificationsEnabled = false
                retained.etag = nil
                retained.lastFetched = nil
                try retained.insert(db)
                try db.execute(sql: "INSERT INTO queue_only_sources (podcastID) VALUES (?)",
                               arguments: [podcastID.uuidString])
            }
            let retainedOnly = try Self.isQueueOnlySource(podcastID, db: db)
            let resolved: (episode: Episode, isNew: Bool)
            if let guid, let id = try Self.storedEpisodeID(guid: guid, like: episode, podcastID: podcastID, db: db),
               let stored = try Episode.fetchOne(db, key: id.uuidString) {
                // The stored audio address may have expired, and a queue-only source isn't refreshed.
                try db.execute(sql: "UPDATE episodes SET audioURL = ? WHERE id = ? AND audioURL IS NOT ?",
                               arguments: [episode.audioURL?.absoluteString, id.uuidString, episode.audioURL?.absoluteString])
                resolved = (stored, false)
            } else {
                resolved = try Self.resolveFeedEpisode(
                    episode, podcastID: podcastID, feedURL: feedURL, preferScopedID: retainedOnly, db: db
                )
            }
            if resolved.isNew {
                var newEpisode = resolved.episode
                // Queue has no subscription lookup for this feed. Preserve the existing preview
                // fallback artwork in the stored record without downloading anything on Add.
                newEpisode.artworkURL = newEpisode.artworkURL ?? source.artworkURL
                newEpisode.isNew = false
                try newEpisode.insert(db)
            }
            let id = resolved.episode.id
            try Self.rememberFeedGUID(guid, for: id, replacing: false, db: db)
            if retainedOnly {
                try db.execute(sql: "INSERT OR IGNORE INTO queue_retained_episodes (episodeID) VALUES (?)",
                               arguments: [id.uuidString])
            }
            if try QueueEntry.fetchOne(db, key: id.uuidString) != nil {
                return .alreadyQueued(id)
            }
            try db.execute(sql: """
                INSERT INTO queue (episodeID, position)
                SELECT ?, COALESCE(MAX(position), 0) + 1 FROM queue
                """, arguments: [id.uuidString])
            return .appended(id)
        }
    }

    static func isQueueOnlySource(_ id: UUID, db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM queue_only_sources WHERE podcastID = ?)",
                          arguments: [id.uuidString]) ?? false
    }

    /// Prefer an existing episode that belongs to this exact feed. The legacy enclosure UUID is
    /// global, so retain it only when unclaimed (or already owned by this feed); new queue-only
    /// records always use the feed-scoped key when there is no existing local record to preserve.
    static func resolveFeedEpisode(
        _ parsed: Episode, podcastID: UUID, feedURL: URL, preferScopedID: Bool, db: Database
    ) throws -> (episode: Episode, isNew: Bool) {
        if let audioURL = parsed.audioURL,
           let sameEnclosure = try Episode.fetchOne(db, sql: """
               SELECT * FROM episodes WHERE podcastID = ? AND audioURL = ?
               ORDER BY id = ? DESC, id LIMIT 1
               """, arguments: [podcastID.uuidString, audioURL.absoluteString, parsed.id.uuidString]) {
            return (sameEnclosure, false)
        }
        let legacy = try Episode.fetchOne(db, key: parsed.id.uuidString)
        if let legacy, legacy.podcastID == podcastID { return (legacy, false) }

        var episode = parsed
        episode.podcastID = podcastID
        if preferScopedID || legacy != nil {
            episode.id = FeedIDs.generateFeedScopedEpisodeID(
                feedURL: feedURL, audioURL: episode.audioURL, fallbackID: parsed.id
            )
            if let scoped = try Episode.fetchOne(db, key: episode.id.uuidString) {
                guard scoped.podcastID == podcastID, scoped.audioURL == episode.audioURL else {
                    throw PreviewQueueError.identityCollision
                }
                return (scoped, false)
            }
        }
        return (episode, true)
    }
}
