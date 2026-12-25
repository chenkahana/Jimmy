import Foundation
import GRDB

/// Public links for sharing, kept apart from `audioURL` so an enclosure can't end up in one.
nonisolated extension Store {
    /// A verified Apple listing is looked up again after this long.
    static let appleLinkLifetime: TimeInterval = 30 * 86_400

    public func podcast(id: UUID) async throws -> Podcast? {
        try await pool.read { db in try Podcast.fetchOne(db, key: id.uuidString) }
    }

    /// Nil when no feed has been read for this show since links were first stored.
    public func shareLinks(podcastID: UUID, now: Date = Date()) async throws -> ShowShareLinks? {
        try await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM show_share_links WHERE podcastID = ?",
                                             arguments: [podcastID.uuidString]) else { return nil }
            return ShowShareLinks(
                siteURL: Self.url(row["siteURL"]), movedFeedURL: Self.url(row["movedFeedURL"]), isUnlisted: row["isUnlisted"],
                appleID: Self.isFresh(row["appleCheckedAt"], now: now) ? row["appleID"] : nil,
                spotifyURL: Self.url(row["spotifyURL"])
            )
        }
    }

    public func shareLinks(episodeID: UUID, now: Date = Date()) async throws -> EpisodeShareLinks? {
        try await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM episode_share_links WHERE episodeID = ?",
                                             arguments: [episodeID.uuidString]) else { return nil }
            return EpisodeShareLinks(
                guid: row["guid"], pageURL: Self.url(row["pageURL"]),
                appleURL: Self.isFresh(row["appleCheckedAt"], now: now) ? Self.url(row["appleURL"]) : nil,
                spotifyURL: Self.url(row["spotifyURL"])
            )
        }
    }

    /// Stores the links in a feed fetched outside a refresh, for the show and the episodes on file.
    /// `requestedEpisodeID` gets an empty entry if the feed no longer lists it, so it isn't fetched for again.
    public func saveShareLinks(from parsed: ParsedFeed, podcastID: UUID, requestedEpisodeID: UUID? = nil) async throws {
        try await pool.write { db in
            guard let podcast = try Podcast.fetchOne(db, key: podcastID.uuidString) else { return }
            try Self.recordShowLinks(parsed.podcast, for: podcastID, db: db)
            for episode in parsed.episodes {
                let resolved = try Self.resolveFeedEpisode(
                    episode, podcastID: podcastID, feedURL: podcast.feedURL, preferScopedID: false, db: db
                )
                if !resolved.isNew { try Self.recordEpisodeLinks(parsed.links[episode.id], for: resolved.episode.id, db: db) }
            }
            if let requestedEpisodeID, try Episode.exists(db, key: requestedEpisodeID.uuidString) {
                try db.execute(sql: "INSERT OR IGNORE INTO episode_share_links (episodeID) VALUES (?)",
                               arguments: [requestedEpisodeID.uuidString])
            }
        }
    }

    /// Does nothing if the show isn't stored (a preview).
    public func saveAppleID(_ appleID: Int, podcastID: UUID, now: Date = Date()) async throws {
        try await pool.write { db in
            guard try Podcast.exists(db, key: podcastID.uuidString) else { return }
            try db.execute(sql: """
                INSERT INTO show_share_links (podcastID, appleID, appleCheckedAt) VALUES (?, ?, ?)
                ON CONFLICT(podcastID) DO UPDATE SET appleID = excluded.appleID, appleCheckedAt = excluded.appleCheckedAt
                """, arguments: [podcastID.uuidString, appleID, now])
        }
    }

    public func saveAppleURL(_ url: URL, episodeID: UUID, now: Date = Date()) async throws {
        try await pool.write { db in
            guard try Episode.exists(db, key: episodeID.uuidString) else { return }
            try db.execute(sql: """
                INSERT INTO episode_share_links (episodeID, appleURL, appleCheckedAt) VALUES (?, ?, ?)
                ON CONFLICT(episodeID) DO UPDATE SET appleURL = excluded.appleURL, appleCheckedAt = excluded.appleCheckedAt
                """, arguments: [episodeID.uuidString, url.absoluteString, now])
        }
    }

    /// Saves a Spotify link the listener added. Returns false for anything but a link of the right
    /// kind to an item that is stored.
    @discardableResult
    public func saveSpotifyURL(_ url: URL, podcastID: UUID) async throws -> Bool {
        guard let link = SpotifyLink.url(url, kind: .show) else { return false }
        return try await pool.write { db in
            guard try Podcast.exists(db, key: podcastID.uuidString) else { return false }
            try db.execute(sql: """
                INSERT INTO show_share_links (podcastID, spotifyURL) VALUES (?, ?)
                ON CONFLICT(podcastID) DO UPDATE SET spotifyURL = excluded.spotifyURL
                """, arguments: [podcastID.uuidString, link.absoluteString])
            return true
        }
    }

    @discardableResult
    public func saveSpotifyURL(_ url: URL, episodeID: UUID) async throws -> Bool {
        guard let link = SpotifyLink.url(url, kind: .episode) else { return false }
        return try await pool.write { db in
            guard try Episode.exists(db, key: episodeID.uuidString) else { return false }
            try db.execute(sql: """
                INSERT INTO episode_share_links (episodeID, spotifyURL) VALUES (?, ?)
                ON CONFLICT(episodeID) DO UPDATE SET spotifyURL = excluded.spotifyURL
                """, arguments: [episodeID.uuidString, link.absoluteString])
            return true
        }
    }

    // MARK: - From the feed

    /// The feed is the authority for its own links, so one it dropped is dropped here too. Apple and
    /// Spotify links stay, unless the feed itself names a Spotify page.
    static func recordShowLinks(_ info: ParsedFeed.PodcastInfo, for id: UUID, db: Database) throws {
        try db.execute(sql: """
            INSERT INTO show_share_links (podcastID, siteURL, movedFeedURL, isUnlisted, spotifyURL) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(podcastID) DO UPDATE SET
                siteURL = excluded.siteURL, movedFeedURL = excluded.movedFeedURL, isUnlisted = excluded.isUnlisted,
                spotifyURL = COALESCE(spotifyURL, excluded.spotifyURL)
            """, arguments: [id.uuidString, info.siteURL?.absoluteString, info.newFeedURL?.absoluteString, info.isUnlisted,
                             SpotifyLink.url(info.siteURL, kind: .show)?.absoluteString])
    }

    static func recordEpisodeLinks(_ links: EpisodeShareLinks?, for id: UUID, db: Database) throws {
        try db.cachedStatement(sql: """
            INSERT INTO episode_share_links (episodeID, guid, pageURL, spotifyURL) VALUES (?, ?, ?, ?)
            ON CONFLICT(episodeID) DO UPDATE SET
                appleURL = CASE WHEN excluded.guid IS guid THEN appleURL ELSE NULL END,
                guid = excluded.guid, pageURL = excluded.pageURL, spotifyURL = COALESCE(spotifyURL, excluded.spotifyURL)
            WHERE excluded.guid IS NOT guid OR excluded.pageURL IS NOT pageURL
               OR (spotifyURL IS NULL AND excluded.spotifyURL IS NOT NULL)
            """).execute(arguments: [id.uuidString, links?.guid, links?.pageURL?.absoluteString, links?.spotifyURL?.absoluteString])
    }

    private static func isFresh(_ date: Date?, now: Date) -> Bool {
        date.map { now.timeIntervalSince($0) < appleLinkLifetime } ?? false
    }

    private static func url(_ string: String?) -> URL? { string.flatMap { URL(string: $0) } }
}
