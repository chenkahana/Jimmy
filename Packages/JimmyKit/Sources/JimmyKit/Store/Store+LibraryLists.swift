import Foundation
import GRDB

/// What the Library screen and smart playlists show, each through a query as narrow as the list itself.
///
/// Lists are read in two steps: which episodes, then those rows. Only the second step reads
/// `progress`, so the position saved every few seconds during playback never repeats a search.
nonisolated extension Store {
    /// Per followed show, unseen episodes published after it was followed or in the last seven days,
    /// whichever reaches further back. Shows without any are left out.
    public func observeNewEpisodeCounts(
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncValueObservation<[UUID: Int]> {
        ValueObservation
            .tracking { db in
                // A show followed or imported just now still shows its last 7 days as new, never the back catalog.
                let rows = try Row.fetchAll(db, sql: Self.newEpisodeCountsSQL,
                                            arguments: [now().addingTimeInterval(-7 * 86_400)])
                return Dictionary(uniqueKeysWithValues: try rows.map {
                    (try StoredUUID.decode($0["id"], column: "podcasts.id"), $0["count"] as Int)
                })
            }
            .removeDuplicates()
            .values(in: pool)
    }

    /// The newest `limit` episodes of followed shows whose title, show title or show author contains
    /// `search`; all of them when it's empty.
    public func observeRecentEpisodeIDs(matching search: String, limit: Int = 100) -> AsyncValueObservation<[UUID]> {
        ValueObservation
            .tracking { db in
                let arguments: StatementArguments = search.isEmpty ? [limit] : [search, search, search, limit]
                return try Self.fetchEpisodeIDs(db, sql: Self.recentEpisodeIDsSQL(searching: !search.isEmpty),
                                                arguments: arguments)
            }
            .removeDuplicates()
            .values(in: pool)
    }

    /// The episodes a smart playlist's `rule` selects right now, in its order.
    public func observeEpisodeIDs(matching rule: PlaylistRule, limit: Int = 50) -> AsyncValueObservation<[UUID]> {
        ValueObservation
            .tracking { db in try Self.fetchEpisodeIDs(matching: rule, limit: limit, db: db) }
            .removeDuplicates()
            .values(in: pool)
    }

    /// The rows for `ids`, in that order, with progress, queue membership and download state.
    /// An episode that is gone is left out.
    public func observeEpisodes(ids: [UUID]) -> AsyncValueObservation<[EpisodeListItem]> {
        ValueObservation
            .tracking { db in try Self.fetchEpisodeListItems(ids: ids, db: db) }
            .removeDuplicates()
            .values(in: pool)
    }

    /// Those of `ids` that belong to a followed show, newest first: Library's Downloads.
    public func observeLibraryEpisodes(among ids: Set<UUID>) -> AsyncValueObservation<[EpisodeListItem]> {
        ValueObservation
            .tracking { db in
                let episodes = try Episode
                    .filter(ids.map(\.uuidString).contains(Column("id")))
                    .filter(sql: "NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = episodes.podcastID)")
                    .order(Column("publishedDate").desc)
                    .fetchAll(db)
                return try Self.wrapAsListItems(episodes, db: db)
            }
            .removeDuplicates()
            .values(in: pool)
    }

    // MARK: - Queries

    static func fetchEpisodeListItems(ids: [UUID], db: Database) throws -> [EpisodeListItem] {
        let episodes = try Episode.filter(ids.map(\.uuidString).contains(Column("id"))).fetchAll(db)
        let byID = Dictionary(episodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try wrapAsListItems(ids.compactMap { byID[$0] }, db: db)
    }

    static func fetchEpisodeIDs(_ db: Database, sql: String, arguments: StatementArguments) throws -> [UUID] {
        try Row.fetchAll(db, sql: sql, arguments: arguments).map {
            try StoredUUID.decode($0["id"], column: "episodes.id")
        }
    }

    /// `CROSS JOIN` keeps SQLite going show by show, so each show reads only its newest index entries.
    static let newEpisodeCountsSQL = """
        SELECT p.id AS id, COUNT(*) AS count FROM podcasts p CROSS JOIN episodes e ON e.podcastID = p.id
        WHERE e.isNew IS NOT 0 AND e.publishedDate > MIN(p.createdAt, ?)
        AND NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = p.id)
        GROUP BY p.id
        """

    static func recentEpisodeIDsSQL(searching: Bool) -> String {
        let search = searching ? """
            AND (e.podcastID IN (SELECT id FROM podcasts WHERE contains_text(title, ?) OR contains_text(author, ?))
                 OR contains_text(e.title, ?))
            """ : ""
        return """
            SELECT e.id AS id FROM episodes e
            WHERE NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = e.podcastID)
            \(search)
            ORDER BY e.publishedDate DESC
            LIMIT ?
            """
    }

    /// `LIKE` ignores case for ASCII only. This matches the way the rest of the app does, in any script.
    static let containsText = DatabaseFunction("contains_text", argumentCount: 2, pure: true) { values in
        guard let text = String.fromDatabaseValue(values[0]), let search = String.fromDatabaseValue(values[1]) else {
            return false
        }
        return text.localizedCaseInsensitiveContains(search)
    }
}
