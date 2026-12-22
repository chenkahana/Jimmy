import Foundation
import GRDB

/// Podcast subscriptions: the Library screen's entire read/write surface onto `Store`.
nonisolated extension Store {
    /// An async sequence of the subscribed podcasts, re-emitted whenever they change — sorted the
    /// way the Library screen has always sorted them: newest episode first (podcasts with no
    /// episode yet sort last), then alphabetically by title as a stable tiebreaker.
    public func observePodcasts() -> AsyncValueObservation<[Podcast]> {
        ValueObservation
            .tracking { db in try Self.fetchSortedPodcasts(db) }
            .removeDuplicates()
            .values(in: pool)
    }

    /// A durable snapshot for work that may start before the Library is observing the store.
    /// Preserves the Library order used when several shows compete for a refresh's queue cap.
    public func subscriptionsForRefresh() async throws -> [Podcast] {
        try await pool.read { db in try Self.fetchSortedPodcasts(db) }
    }

    /// Follows a feed or promotes its queue-only source in place. A known same-feed enclosure
    /// keeps its local ID, so queue membership, downloads and listening state survive Follow.
    public func subscribe(feedURL: URL, parsed: ParsedFeed, etag: String? = nil) async throws -> Podcast {
        try await pool.write { db in
            let existing = try Self.podcastForFeed(feedURL, db: db)
            if let existing, try !Self.isQueueOnlySource(existing.id, db: db) {
                // A repeated Follow is not a subscription change, but the freshly fetched feed can
                // supply metadata missing from episodes kept under the existing IDs.
                try Self.recordShowLinks(parsed.podcast, for: existing.id, db: db)
                for episode in parsed.episodes {
                    let resolved = try Self.resolveFeedEpisode(
                        episode, podcastID: existing.id, feedURL: feedURL, preferScopedID: false, db: db
                    )
                    guard !resolved.isNew else { continue }
                    try Self.recordFeedExtras(from: parsed, parsedID: episode.id, for: resolved.episode.id, db: db)
                    try Self.recordEpisodeLinks(parsed.links[episode.id], for: resolved.episode.id, db: db)
                }
                return existing
            }

            let title = parsed.podcast.title ?? existing?.title ?? feedURL.absoluteString
            var podcast = existing ?? Podcast(
                id: FeedIDs.generatePodcastID(from: feedURL), title: title, cleanTitle: title,
                author: "", feedURL: feedURL
            )
            podcast.title = title
            podcast.cleanTitle = title
            podcast.author = parsed.podcast.author ?? podcast.author
            podcast.description = parsed.podcast.description ?? podcast.description
            podcast.artworkURL = parsed.podcast.artworkURL ?? podcast.artworkURL
            podcast.lastEpisodeDate = parsed.episodes.compactMap(\.publishedDate).max() ?? podcast.lastEpisodeDate
            podcast.etag = etag
            podcast.lastFetched = Date()
            podcast.updatedAt = Date()
            if existing == nil { try podcast.insert(db) } else { try podcast.update(db) }
            try Self.recordShowLinks(parsed.podcast, for: podcast.id, db: db)

            for episode in parsed.episodes {
                let resolved = try Self.resolveFeedEpisode(
                    episode, podcastID: podcast.id, feedURL: feedURL, preferScopedID: false, db: db
                )
                if resolved.isNew { try resolved.episode.insert(db) }
                try Self.recordFeedExtras(from: parsed, parsedID: episode.id, for: resolved.episode.id, db: db)
                try Self.recordEpisodeLinks(parsed.links[episode.id], for: resolved.episode.id, db: db)
            }
            try db.execute(sql: "DELETE FROM queue_only_sources WHERE podcastID = ?",
                           arguments: [podcast.id.uuidString])
            return podcast
        }
    }

    /// Delete subscription-only episodes and close their queue gaps. Explicitly retained episodes
    /// stay playable; their source reverts to queue-only rather than counting as a Follow.
    public func unsubscribe(_ podcastID: UUID) async throws {
        try await pool.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: podcastID.uuidString),
                  try !Self.isQueueOnlySource(podcastID, db: db) else { return }
            let ids = try String.fetchAll(db, sql: """
                SELECT id FROM episodes WHERE podcastID = ?
                AND NOT EXISTS (SELECT 1 FROM queue_retained_episodes WHERE episodeID = episodes.id)
                """, arguments: [podcastID.uuidString])
            for id in ids {
                guard let uuid = UUID(uuidString: id) else { throw StoreError.badID(column: "episodes.id") }
                try Self.removeFromQueue(uuid, db: db)
                _ = try Episode.deleteOne(db, key: id)
            }
            try db.execute(sql: "DELETE FROM feed_refresh_attempts WHERE podcastID = ?",
                           arguments: [podcastID.uuidString])
            if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM episodes WHERE podcastID = ?)",
                                 arguments: [podcastID.uuidString]) == true {
                podcast.autoAddToQueue = false
                podcast.notificationsEnabled = false
                podcast.etag = nil
                podcast.lastFetched = nil
                try podcast.update(db)
                try db.execute(sql: "INSERT INTO queue_only_sources (podcastID) VALUES (?)",
                               arguments: [podcastID.uuidString])
            } else {
                _ = try Podcast.deleteOne(db, key: podcastID.uuidString)
            }
        }
    }

    /// Applies one feed's refresh outcome: `.notModified` and a failed outcome are both no-ops
    /// here (the caller, `AppModel.refreshAll`, surfaces a failure itself). `.updated` upserts any
    /// new episodes — an episode already on file is left exactly as it is, with its progress,
    /// played state, and every other legacy column untouched — and updates the podcast's own
    /// metadata and conditional-GET validator. Feed attachment sources are updated separately
    /// from the core episode record.
    ///
    /// - Returns: The ids of episodes this call actually inserted (i.e. that weren't already in
    ///   the store), for callers that auto-add new episodes to the queue.
    @discardableResult
    public func apply(_ outcome: FeedRefreshOutcome) async throws -> [UUID] {
        guard case .success(.updated(let parsed, let etag, _)) = outcome.result else { return [] }

        return try await pool.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: outcome.podcastID.uuidString),
                  try !Self.isQueueOnlySource(podcast.id, db: db) else { return [] }

            var insertedIDs: [UUID] = []
            for episode in parsed.episodes {
                let resolved = try Self.resolveFeedEpisode(
                    episode, podcastID: podcast.id, feedURL: podcast.feedURL, preferScopedID: false, db: db
                )
                if resolved.isNew {
                    try resolved.episode.insert(db)
                    insertedIDs.append(resolved.episode.id)
                }
                try Self.recordFeedExtras(from: parsed, parsedID: episode.id, for: resolved.episode.id, db: db)
                try Self.recordEpisodeLinks(parsed.links[episode.id], for: resolved.episode.id, db: db)
            }
            try Self.recordShowLinks(parsed.podcast, for: podcast.id, db: db)

            let latestEpisodeDate = try Date.fetchOne(
                db,
                sql: "SELECT MAX(publishedDate) FROM episodes WHERE podcastID = ?",
                arguments: [outcome.podcastID.uuidString]
            )

            podcast.title = parsed.podcast.title ?? podcast.title
            podcast.author = parsed.podcast.author ?? podcast.author
            podcast.description = parsed.podcast.description ?? podcast.description
            podcast.artworkURL = parsed.podcast.artworkURL ?? podcast.artworkURL
            podcast.lastEpisodeDate = latestEpisodeDate ?? podcast.lastEpisodeDate
            podcast.etag = etag
            podcast.lastFetched = Date()
            podcast.updatedAt = Date()
            try podcast.update(db)

            return insertedIDs
        }
    }

    /// Sets whether newly-fetched episodes of `podcastID` are auto-added to the queue (see
    /// `AppModel.refreshAll()`). A no-op if `podcastID` isn't subscribed.
    public func setAutoAddToQueue(_ enabled: Bool, podcastID: UUID) async throws {
        try await pool.write { db in
            try db.execute(
                sql: """
                    UPDATE podcasts SET autoAddToQueue = ? WHERE id = ?
                    AND NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id)
                    """,
                arguments: [enabled, podcastID.uuidString]
            )
        }
    }

    /// Inserts `episode` under `podcast`, creating `podcast` first if this is its first episode
    /// (idempotent on id, like `subscribe`). Used for locally imported audio, which has no feed to
    /// subscribe to — every import after the first lands on the same already-inserted podcast row.
    public func addLocalEpisode(_ episode: Episode, to podcast: Podcast) async throws {
        try await pool.write { db in
            if try Podcast.fetchOne(db, key: podcast.id.uuidString) == nil {
                try podcast.insert(db)
            }
            try episode.insert(db, onConflict: .replace)
        }
    }

    private static func fetchSortedPodcasts(_ db: Database) throws -> [Podcast] {
        try Podcast.fetchAll(db, sql: """
            SELECT * FROM podcasts
            WHERE NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id)
            ORDER BY lastEpisodeDate IS NULL, lastEpisodeDate DESC, title COLLATE NOCASE ASC
            """)
    }
}
