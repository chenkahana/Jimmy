import Foundation
import GRDB

/// What a refresh needs to know about a feed besides its episodes: whether it changed, and where it lives.
nonisolated extension Store {
    /// Requests for `podcasts`, in the same order. Validators are included only if they were saved for
    /// the show's current address by this version of the parser, so anything else is read in full. So is
    /// a show with no stored episodes: a "not changed" answer would never bring them back.
    public func feedRefreshRequests(for podcasts: [Podcast], now: Date = Date()) async throws -> [FeedRefreshRequest] {
        try await pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT podcasts.id, podcasts.feedURL AS address, links.movedFeedURL, attempts.attemptedAt,
                       saved.etag, saved.lastModified, saved.fingerprint
                FROM podcasts
                LEFT JOIN show_share_links links ON links.podcastID = podcasts.id
                LEFT JOIN feed_validators saved ON saved.podcastID = podcasts.id
                    AND saved.feedURL = podcasts.feedURL AND saved.parserVersion = ?
                    AND EXISTS (SELECT 1 FROM episodes WHERE podcastID = podcasts.id)
                LEFT JOIN feed_refresh_attempts attempts ON attempts.podcastID = podcasts.id
                """, arguments: [FeedParser.version])
            var savedByID: [UUID: Row] = [:]
            var takenFeedKeys = Set<String>()
            for row in rows {
                savedByID[try StoredUUID.decode(row["id"], column: "podcasts.id")] = row
                if let address = URL(string: row["address"]) { takenFeedKeys.insert(FeedURLNormalizer.key(for: address)) }
            }
            var formerByID: [UUID: [(url: URL, hasFailed: Bool)]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT * FROM former_feed_addresses ORDER BY rowid DESC") {
                guard let url = URL(string: row["feedURL"]), !takenFeedKeys.contains(row["feedKey"]) else { continue }
                formerByID[try StoredUUID.decode(row["podcastID"], column: "former_feed_addresses.podcastID"), default: []]
                    .append((url, row["hasFailed"]))
            }
            var knownItems: [UUID: Set<String>] = [:]
            for id in formerByID.keys { knownItems[id] = try Self.knownItems(podcastID: id, db: db) }
            return podcasts.map { podcast in
                let former = formerByID[podcast.id] ?? []
                let saved = savedByID[podcast.id]
                let lastAttempt: Date? = saved?["attemptedAt"]
                let announced = (saved?["movedFeedURL"] as String?).flatMap { URL(string: $0) }
                return FeedRefreshRequest(
                    podcastID: podcast.id, feedURL: podcast.feedURL,
                    etag: saved?["etag"], lastModified: saved?["lastModified"], fingerprint: saved?["fingerprint"],
                    announcedURL: announced.flatMap { takenFeedKeys.contains(FeedURLNormalizer.key(for: $0)) ? nil : $0 },
                    isMoveDue: lastAttempt.map { !Calendar.current.isDate($0, inSameDayAs: now) } ?? true,
                    takenFeedKeys: takenFeedKeys, formerURLs: former.map(\.url),
                    failedURLs: former.filter(\.hasFailed).map(\.url), knownItems: knownItems[podcast.id] ?? []
                )
            }
        }
    }

    /// Where to read the feed at `url`: the current address if a stored show used to live at `url`.
    public func currentFeedURL(for url: URL) async throws -> URL {
        try await pool.read { db in try Self.podcastForFeed(url, db: db)?.feedURL ?? url }
    }

    /// Whether `parsed` has an episode of the stored show at `feedURL`. An address the show left can belong to
    /// another show by now.
    public func sharesEpisode(_ parsed: ParsedFeed, withShowAt feedURL: URL) async throws -> Bool {
        try await pool.read { db in
            guard let show = try Self.podcastForFeed(feedURL, db: db) else { return false }
            return parsed.hasItem(in: try Self.knownItems(podcastID: show.id, db: db))
        }
    }

    /// The GUIDs and audio addresses of a show's stored episodes.
    private static func knownItems(podcastID: UUID, db: Database) throws -> Set<String> {
        try Set(String.fetchAll(db, sql: """
            SELECT feedGUID FROM episodes WHERE podcastID = :id AND feedGUID IS NOT NULL
            UNION ALL SELECT audioURL FROM episodes WHERE podcastID = :id AND audioURL IS NOT NULL
            """, arguments: ["id": podcastID.uuidString]))
    }

    /// `FeedURLNormalizer` keys of every address a followed show has or had.
    public func followedFeedKeys() async throws -> Set<String> {
        try await pool.read { db in
            let isFollowed = "NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id)"
            let current = try String.fetchAll(db, sql: "SELECT feedURL FROM podcasts WHERE \(isFollowed)")
            let former = try String.fetchAll(db, sql: """
                SELECT feedKey FROM former_feed_addresses JOIN podcasts ON podcasts.id = podcastID WHERE \(isFollowed)
                """)
            return Set(current.compactMap { URL(string: $0) }.map(FeedURLNormalizer.key) + former)
        }
    }

    /// The show at `feedURL`, now or before it moved.
    static func podcastForFeed(_ feedURL: URL, db: Database) throws -> Podcast? {
        if let exact = try Podcast.filter(Column("feedURL") == feedURL.absoluteString).fetchOne(db) {
            return exact
        }
        let key = FeedURLNormalizer.key(for: feedURL)
        if let sameFeed = try Podcast.order(Column("id")).fetchAll(db)
            .first(where: { FeedURLNormalizer.key(for: $0.feedURL) == key }) {
            return sameFeed
        }
        if let moved = try Podcast.fetchOne(db, sql: """
            SELECT podcasts.* FROM podcasts JOIN former_feed_addresses ON podcastID = podcasts.id WHERE feedKey = ?
            """, arguments: [key]) {
            return moved
        }
        // A backup carries a moved show's ID, which was made from its first address, but not that address.
        return try Podcast.fetchOne(db, key: FeedIDs.generatePodcastID(from: feedURL).uuidString)
    }

    /// Switches `podcast` to `url`, unless another show has that address. Its ID stays, and with it
    /// everything that belongs to its episodes. The old address stays known, in case the new one fails.
    static func moveFeed(of podcast: inout Podcast, to url: URL, oldAddressFailed: Bool = false, db: Database) throws -> Bool {
        if let owner = try podcastForFeed(url, db: db), owner.id != podcast.id { return false }
        try db.execute(sql: "DELETE FROM former_feed_addresses WHERE feedKey = ?", arguments: [FeedURLNormalizer.key(for: url)])
        try db.execute(sql: """
            INSERT OR REPLACE INTO former_feed_addresses (feedKey, feedURL, hasFailed, podcastID) VALUES (?, ?, ?, ?)
            """, arguments: [FeedURLNormalizer.key(for: podcast.feedURL), podcast.feedURL.absoluteString,
                             oldAddressFailed, podcast.id.uuidString])
        podcast.feedURL = url
        return true
    }

    /// A nil `fingerprint` forgets what was saved, so the next refresh reads the feed in full.
    static func saveValidators(
        etag: String?, lastModified: String?, fingerprint: String?, for podcast: Podcast, db: Database
    ) throws {
        guard let fingerprint else {
            return try db.execute(sql: "DELETE FROM feed_validators WHERE podcastID = ?", arguments: [podcast.id.uuidString])
        }
        try db.execute(sql: """
            INSERT OR REPLACE INTO feed_validators (podcastID, feedURL, parserVersion, etag, lastModified, fingerprint)
            VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [podcast.id.uuidString, podcast.feedURL.absoluteString, FeedParser.version,
                             etag, lastModified, fingerprint])
    }

    /// The feed is the same, but the server may have new validators for it, and an episode dated
    /// tomorrow may have arrived.
    static func applyUnchanged(podcastID: UUID, validators: (etag: String?, lastModified: String?)?, db: Database) throws {
        if let validators {
            try db.execute(sql: """
                UPDATE feed_validators SET etag = ?, lastModified = ?
                WHERE podcastID = ? AND (etag IS NOT ? OR lastModified IS NOT ?)
                """, arguments: [validators.etag, validators.lastModified, podcastID.uuidString,
                                 validators.etag, validators.lastModified])
        }
        guard let latest = try latestEpisodeDate(podcastID: podcastID, db: db) else { return }
        try db.execute(sql: "UPDATE podcasts SET lastEpisodeDate = ? WHERE id = ? AND lastEpisodeDate IS NOT ?",
                       arguments: [latest, podcastID.uuidString, latest])
    }

    static func latestEpisodeDate(podcastID: UUID, db: Database) throws -> Date? {
        try Date.fetchOne(db, sql: "SELECT MAX(publishedDate) FROM episodes WHERE podcastID = ? AND publishedDate <= ?",
                          arguments: [podcastID.uuidString, ParsedFeed.latestPlausibleDate()])
    }
}
