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
    /// `fingerprint` is `FeedParser.fingerprint(of:)` of the document `parsed` was read from.
    public func subscribe(
        feedURL: URL, parsed: ParsedFeed, etag: String? = nil, lastModified: String? = nil, fingerprint: String? = nil
    ) async throws -> Podcast {
        try await pool.write { db in
            let existing = try Self.podcastForFeed(feedURL, db: db)
            if let existing, try !Self.isQueueOnlySource(existing.id, db: db) {
                // A repeated Follow is not a subscription change, but the freshly fetched feed can
                // supply metadata missing from episodes kept under the existing IDs.
                if !parsed.isPartial { try Self.recordShowLinks(parsed.podcast, for: existing.id, db: db) }
                try Self.merge(parsed, into: existing, insertsNew: false, updatesExisting: false, db: db)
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
            podcast.lastEpisodeDate = parsed.latestEpisodeDate() ?? podcast.lastEpisodeDate
            podcast.etag = etag
            podcast.lastFetched = Date()
            podcast.updatedAt = Date()
            if existing == nil { try podcast.insert(db) } else { try podcast.update(db) }
            if !parsed.isPartial { try Self.recordShowLinks(parsed.podcast, for: podcast.id, db: db) }
            try Self.saveValidators(etag: etag, lastModified: lastModified,
                                    fingerprint: parsed.isPartial ? nil : fingerprint, for: podcast, db: db)
            try Self.merge(parsed, into: podcast, insertsNew: true, updatesExisting: false, db: db)
            try db.execute(sql: "DELETE FROM queue_only_sources WHERE podcastID = ?",
                           arguments: [podcast.id.uuidString])
            return podcast
        }
    }

    /// Delete subscription-only episodes and close their queue gaps. Explicitly retained episodes
    /// stay playable; their source reverts to queue-only rather than counting as a Follow.
    ///
    /// - Returns: The ids of the deleted episodes, whose downloaded files are now the caller's to remove.
    @discardableResult
    public func unsubscribe(_ podcastID: UUID) async throws -> [UUID] {
        try await pool.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: podcastID.uuidString),
                  try !Self.isQueueOnlySource(podcastID, db: db) else { return [] }
            let ids = try String.fetchAll(db, sql: """
                SELECT id FROM episodes WHERE podcastID = ?
                AND NOT EXISTS (SELECT 1 FROM queue_retained_episodes WHERE episodeID = episodes.id)
                """, arguments: [podcastID.uuidString])
            var deletedIDs: [UUID] = []
            for id in ids {
                guard let uuid = UUID(uuidString: id) else { throw StoreError.badID(column: "episodes.id") }
                try Self.removeFromQueue(uuid, db: db)
                _ = try Episode.deleteOne(db, key: id)
                deletedIDs.append(uuid)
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
            return deletedIDs
        }
    }

    /// Applies one feed's refresh outcome. A failed outcome is a no-op here (the caller,
    /// `AppModel.refreshAll`, surfaces it). `.updated` upserts any episodes by feed-scoped publisher
    /// GUID where known, then the existing enclosure/ID rules. Publisher metadata can change, but the
    /// stored episode ID and all listener-owned state stay. Rows are written only where something
    /// differs, so a refresh that brings nothing new doesn't redraw every screen that observes them.
    ///
    /// - Returns: The ids of episodes this call actually inserted (i.e. that weren't already in
    ///   the store), for callers that auto-add new episodes to the queue.
    @discardableResult
    public func apply(_ outcome: FeedRefreshOutcome) async throws -> [UUID] {
        guard case .success(let success) = outcome.result else { return [] }

        return try await pool.write { db in
            guard let podcast = try Podcast.fetchOne(db, key: outcome.podcastID.uuidString),
                  try !Self.isQueueOnlySource(podcast.id, db: db) else { return [] }

            let parsed: ParsedFeed, etag: String?, lastModified: String?
            switch success {
            case .notModified:
                try Self.applyUnchanged(podcastID: podcast.id, validators: nil, db: db)
                return []
            case .unchanged(let etag, let lastModified):
                try Self.applyUnchanged(podcastID: podcast.id, validators: (etag, lastModified), db: db)
                return []
            case .updated(let feed, let newETag, let newLastModified):
                (parsed, etag, lastModified) = (feed, newETag, newLastModified)
            }

            var updated = podcast
            var isMoving = false
            if let newURL = outcome.movedTo { isMoving = try Self.moveFeed(of: &updated, to: newURL, db: db) }

            let insertedIDs = try Self.merge(
                parsed, into: updated, insertsNew: true, updatesExisting: true, isMoving: isMoving, db: db
            )
            if !parsed.isPartial { try Self.recordShowLinks(parsed.podcast, for: podcast.id, db: db) }

            updated.title = parsed.podcast.title ?? podcast.title
            updated.author = parsed.podcast.author ?? podcast.author
            updated.description = parsed.podcast.description ?? podcast.description
            updated.artworkURL = parsed.podcast.artworkURL ?? podcast.artworkURL
            let limit = ParsedFeed.latestPlausibleDate()
            updated.lastEpisodeDate = try Self.latestEpisodeDate(podcastID: podcast.id, db: db)
                ?? podcast.lastEpisodeDate.flatMap { $0 <= limit ? $0 : nil }
            if updated != podcast {
                updated.etag = etag
                updated.lastFetched = Date()
                updated.updatedAt = Date()
                try updated.update(db)
            }
            // What was read at an address the show couldn't move to says nothing about its own address.
            let isOwnFeed = outcome.movedTo == nil || isMoving
            try Self.saveValidators(etag: etag, lastModified: lastModified,
                                    fingerprint: isOwnFeed ? outcome.fingerprint : nil, for: updated, db: db)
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

    // MARK: - Matching feed items to stored episodes

    private struct FeedItem {
        let episode: Episode
        let guid: String?
        /// False if the feed uses the GUID for several items. It must not cause an arbitrary merge
        /// between their listener histories.
        let hasUniqueGUID: Bool
    }

    private struct TitleAndDate: Hashable {
        let title: String
        let second: Int

        init?(_ title: String, _ date: Date?) {
            guard let date else { return nil }
            self.title = title
            second = Int(date.timeIntervalSince1970.rounded())
        }
    }

    private static func feedItems(_ parsed: ParsedFeed) -> [FeedItem] {
        let aligned = parsed.publisherItemGUIDs.count == parsed.episodes.count
        let guids = parsed.episodes.enumerated().map { index, episode -> String? in
            let candidate = aligned ? parsed.publisherItemGUIDs[index]
                : parsed.guids[episode.id] ?? parsed.links[episode.id]?.guid
            guard let candidate, !candidate.isEmpty else { return nil }
            return candidate
        }
        let counts = Dictionary(grouping: guids.compactMap { $0 }, by: { $0 }).mapValues { $0.count }
        return zip(parsed.episodes, guids).map { episode, guid in
            FeedItem(episode: episode, guid: guid, hasUniqueGUID: guid.map { counts[$0] == 1 } ?? false)
        }
    }

    /// Brings `podcast`'s stored episodes up to date with `parsed`.
    /// - Returns: The IDs of inserted episodes.
    @discardableResult
    private static func merge(
        _ parsed: ParsedFeed, into podcast: Podcast, insertsNew: Bool, updatesExisting: Bool,
        isMoving: Bool = false, db: Database
    ) throws -> [UUID] {
        let items = feedItems(parsed)
        let enclosureByGUID = Dictionary(
            items.filter(\.hasUniqueGUID).compactMap { item in item.guid.map { ($0, item.episode.audioURL) } },
            uniquingKeysWith: { first, _ in first }
        )
        var insertedIDs: [UUID] = []
        // The first item to claim a row keeps it. Otherwise two items with one enclosure would take
        // turns rewriting the row on every refresh.
        var claimed = Set<UUID>()
        // Read only when an item has no other match, and before anything is inserted.
        var renamed: [TitleAndDate: UUID]?

        for item in items {
            let parsedID = item.episode.id
            var (episode, isNew, acceptsMetadata) = try resolvePublisherEpisode(
                item, enclosureByGUID: enclosureByGUID, podcast: podcast, db: db
            )
            var replacesGUID = false
            if isNew {
                if renamed == nil { renamed = try episodesMissing(from: items, podcastID: podcast.id, isMoving: isMoving, db: db) }
                if let key = TitleAndDate(item.episode.title, item.episode.publishedDate),
                   let match = renamed?[key], !claimed.contains(match) {
                    episode.id = match
                    isNew = false
                    replacesGUID = true
                }
            }
            guard acceptsMetadata, !isNew || insertsNew, claimed.insert(episode.id).inserted else { continue }
            if isNew {
                try episode.insert(db)
                insertedIDs.append(episode.id)
            } else if updatesExisting {
                try updatePublisherMetadata(item.episode, for: episode.id, db: db)
            }
            try rememberFeedGUID(item.guid, for: episode.id, replacing: replacesGUID, db: db)
            try recordFeedExtras(from: parsed, parsedID: parsedID, for: episode.id, db: db)
            try recordEpisodeLinks(parsed.links[parsedID], for: episode.id, db: db)
        }
        return insertedIDs
    }

    /// Stored episodes that no item names by GUID or enclosure, by title and exact date, for an item
    /// whose enclosure changed before its GUID was known. Leaves out a title and date that several
    /// items or several rows share. A row with a GUID counts only while the show is moving, when a new
    /// host may have given every item a new GUID.
    private static func episodesMissing(
        from items: [FeedItem], podcastID: UUID, isMoving: Bool, db: Database
    ) throws -> [TitleAndDate: UUID] {
        let guids = Set(items.compactMap(\.guid))
        let enclosures = Set(items.compactMap { $0.episode.audioURL?.absoluteString })
        let itemCounts = Dictionary(items.compactMap { TitleAndDate($0.episode.title, $0.episode.publishedDate) }
            .map { ($0, 1) }, uniquingKeysWith: +)

        var rowsByKey: [TitleAndDate: [Row]] = [:]
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, title, publishedDate, audioURL, feedGUID FROM episodes
            WHERE podcastID = ? AND publishedDate IS NOT NULL
            """, arguments: [podcastID.uuidString])
        for row in rows {
            guard let key = TitleAndDate(row["title"], row["publishedDate"]), itemCounts[key] == 1 else { continue }
            rowsByKey[key, default: []].append(row)
        }
        return try rowsByKey.compactMapValues { rows in
            guard rows.count == 1, let row = rows.first else { return nil }
            if let enclosure: String = row["audioURL"], enclosures.contains(enclosure) { return nil }
            if let guid: String = row["feedGUID"], !isMoving || guids.contains(guid) { return nil }
            return try StoredUUID.decode(row["id"], column: "episodes.id")
        }
    }

    private static func resolvePublisherEpisode(
        _ item: FeedItem, enclosureByGUID: [String: URL?], podcast: Podcast, db: Database
    ) throws -> (episode: Episode, isNew: Bool, acceptsMetadata: Bool) {
        if let guid = item.guid, item.hasUniqueGUID {
            let matches = try Episode.fetchAll(
                db.cachedStatement(sql: "SELECT * FROM episodes WHERE podcastID = ? AND feedGUID = ? LIMIT 2"),
                arguments: [podcast.id.uuidString, guid]
            )
            if matches.count == 1 { return (matches[0], false, true) }
        }
        func newEpisode(guid: String) -> Episode {
            var episode = item.episode
            episode.id = FeedIDs.generateFeedScopedEpisodeID(feedURL: podcast.feedURL, guid: guid)
            episode.podcastID = podcast.id
            return episode
        }
        let resolved: (episode: Episode, isNew: Bool)
        do {
            resolved = try resolveFeedEpisode(
                item.episode, podcastID: podcast.id, feedURL: podcast.feedURL, preferScopedID: false, db: db
            )
        } catch PreviewQueueError.identityCollision {
            // The ID made from this enclosure belongs to an episode that has moved to another one.
            guard let guid = item.guid, item.hasUniqueGUID else { return (item.episode, false, false) }
            return (newEpisode(guid: guid), true, true)
        }
        if !resolved.isNew, let guid = item.guid,
           let previous = try String.fetchOne(
               db.cachedStatement(sql: "SELECT feedGUID FROM episodes WHERE id = ? AND feedGUID IS NOT NULL"),
               arguments: [resolved.episode.id.uuidString]
           ), previous != guid {
            // The stored episode is in the feed at another address, so this is a new item that took over
            // the old one: a fixed "latest episode" address, for example.
            if item.hasUniqueGUID, let current = enclosureByGUID[previous], current != item.episode.audioURL {
                return (newEpisode(guid: guid), true, true)
            }
            // A publisher reused the enclosure or changed its GUID. Do not relabel the
            // listener's episode as the other item. The prior Apple verification is no longer
            // safe to surface once the publisher no longer identifies the enclosure the same way.
            try db.execute(sql: """
                UPDATE episode_share_links SET appleURL = NULL, appleCheckedAt = NULL
                WHERE episodeID = ? AND (appleURL IS NOT NULL OR appleCheckedAt IS NOT NULL)
                """, arguments: [resolved.episode.id.uuidString])
            return (resolved.episode, false, false)
        }
        return (resolved.episode, resolved.isNew, true)
    }

    private static func rememberFeedGUID(_ guid: String?, for id: UUID, replacing: Bool, db: Database) throws {
        guard let guid else { return }
        try db.cachedStatement(sql: """
            UPDATE episodes SET feedGUID = ? WHERE id = ? AND (feedGUID IS NULL OR (? AND feedGUID <> ?))
            """).execute(arguments: [guid, id.uuidString, replacing, guid])
    }

    private static func updatePublisherMetadata(_ episode: Episode, for id: UUID, db: Database) throws {
        // Do not write the entire record: legacy listener columns and download/queue keys stay.
        // Temporary omission of an enclosure or other optional field shouldn't clear a value.
        try db.cachedStatement(sql: """
            UPDATE episodes SET title = :title, audioURL = COALESCE(:audioURL, audioURL),
                publishedDate = COALESCE(:publishedDate, publishedDate), duration = COALESCE(:duration, duration),
                artworkURL = COALESCE(:artworkURL, artworkURL), description = COALESCE(:description, description)
            WHERE id = :id AND (
                title IS NOT :title OR audioURL IS NOT COALESCE(:audioURL, audioURL)
                OR publishedDate IS NOT COALESCE(:publishedDate, publishedDate)
                OR duration IS NOT COALESCE(:duration, duration)
                OR artworkURL IS NOT COALESCE(:artworkURL, artworkURL)
                OR description IS NOT COALESCE(:description, description)
            )
            """).execute(arguments: [
                "title": episode.title, "audioURL": episode.audioURL?.absoluteString,
                "publishedDate": episode.publishedDate, "duration": episode.duration,
                "artworkURL": episode.artworkURL?.absoluteString, "description": episode.description,
                "id": id.uuidString
            ])
    }

    private static func fetchSortedPodcasts(_ db: Database) throws -> [Podcast] {
        try Podcast.fetchAll(db, sql: """
            SELECT * FROM podcasts
            WHERE NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id)
            ORDER BY lastEpisodeDate IS NULL, lastEpisodeDate DESC, title COLLATE NOCASE ASC
            """)
    }
}
