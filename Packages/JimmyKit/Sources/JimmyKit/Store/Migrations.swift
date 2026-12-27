import Foundation
import GRDB

/// Legacy on-disk data to import, once, during the `v20_legacy_import` migration. Decoding
/// happens inside that migration (not by the caller), so this type owns exactly how each
/// legacy format is read — matching `Tests/Fixtures/LegacyData/README.md`'s decoder
/// configurations. A `nil` field (or a `nil` `LegacyInput` passed to `Store.init`) is a no-op
/// for that piece of data.
public nonisolated struct LegacyInput: Sendable {
    /// UserDefaults key `"saved_podcasts"`: plain `JSONDecoder()` -> `[Podcast]`.
    public var savedPodcastsData: Data?
    /// `Documents/AppData/podcasts.json`: plain `JSONDecoder()` -> `[Podcast]`.
    public var appDataPodcastsData: Data?
    /// UserDefaults key `"episode_queue"`: plain `JSONDecoder()` -> `[Episode]` (legacy shape).
    public var episodeQueueData: Data?
    /// `Documents/listening_stats.json`: `JSONDecoder` with `.iso8601` -> `ListeningStats`.
    public var listeningStatsData: Data?
    /// The last episode the user was playing, from wherever today's app tracks it.
    public var lastPlayedEpisodeID: UUID?

    public init(
        savedPodcastsData: Data? = nil,
        appDataPodcastsData: Data? = nil,
        episodeQueueData: Data? = nil,
        listeningStatsData: Data? = nil,
        lastPlayedEpisodeID: UUID? = nil
    ) {
        self.savedPodcastsData = savedPodcastsData
        self.appDataPodcastsData = appDataPodcastsData
        self.episodeQueueData = episodeQueueData
        self.listeningStatsData = listeningStatsData
        self.lastPlayedEpisodeID = lastPlayedEpisodeID
    }
}

/// New, additive migrations layered on top of the 17 frozen `LegacyMigrations`. These never
/// drop or alter an existing legacy table or column — today's app keeps reading and writing
/// them unchanged until its screens move onto `Store`.
nonisolated enum Migrations {
    static func register(on migrator: inout DatabaseMigrator, legacy: LegacyInput?) {
        migrator.registerMigration("v18_uuid_text") { db in
            try Self.convertBlobUUIDsToText(db)
        }
        migrator.registerMigration("v19_progress") { db in
            try Self.runProgressBackfill(db)
            try Self.runQueueBackfill(db)
        }
        migrator.registerMigration("v20_legacy_import") { db in
            try Self.runLegacyImport(db, legacy: legacy)
        }
        migrator.registerMigration("v21_playlists") { db in
            try db.create(table: "playlists", ifNotExists: true) { t in
                t.column("id", .text).primaryKey().notNull()
                t.column("name", .text).notNull()
                t.column("rule", .text).notNull()
            }
        }
        migrator.registerMigration("v22_downloads") { db in
            try Self.runDownloadsBackfill(db)
        }
        migrator.registerMigration("v23_resync_queue") { db in
            // The old app kept writing `playback_state.queuePosition` after `v19_progress`'s one-time
            // copy, until this PR moved every queue reader and writer onto `queue`. Rebuild `queue`
            // from that legacy column once more; from here on `queue` is the only queue.
            // Progress isn't re-synced here — it stays on the legacy columns until PR 16.
            try Self.runQueueBackfill(db)
        }
        migrator.registerMigration("v24_resync_progress") { db in
            // The old app kept writing `episodes.playbackPosition`/`played`/`status` and
            // `playback_state.position`/`finished` after `v19_progress`'s one-time copy, until this
            // PR (16) moved playback onto `Playback`/`progress`. Re-run the same backfill once more
            // so `progress` catches up with whatever those legacy columns became since v19 ran.
            try Self.runProgressBackfill(db)
        }
        migrator.registerMigration("v25_seed_smart_playlists") { db in
            try Self.seedSmartPlaylists(db)
        }
        migrator.registerMigration("v26_audio_analysis") { db in
            try db.create(table: "audio_analysis", ifNotExists: true) { t in
                t.column("episodeID", .text).primaryKey().notNull()
                t.column("integratedLUFS", .double)
                t.column("samplePeak", .double).notNull()
                // JSON array of {start, end} seconds.
                t.column("silenceRanges", .text).notNull()
                t.column("analyzedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v27_queue_retention") { db in
            try db.execute(sql: """
                CREATE TABLE queue_only_sources (
                    podcastID TEXT NOT NULL PRIMARY KEY REFERENCES podcasts(id) ON DELETE CASCADE
                );
                CREATE TABLE queue_retained_episodes (
                    episodeID TEXT NOT NULL PRIMARY KEY REFERENCES episodes(id) ON DELETE CASCADE
                );
                """)
        }
        migrator.registerMigration("v28_preserve_cleared_badges") { db in
            // Before visibility was persisted, progress hid these badges. Preserve that state once
            // during the update instead of showing old badges again. Future progress is unrelated.
            try db.execute(sql: """
                UPDATE episodes SET isNew = 0 WHERE isNew IS NOT 0 AND id IN (
                    SELECT episodeID FROM progress WHERE position <> 0 OR isFinished = 1
                )
                """)
        }
        migrator.registerMigration("v29_feed_refresh_attempts") { db in
            try db.execute(sql: """
                CREATE TABLE feed_refresh_attempts (
                    podcastID TEXT NOT NULL PRIMARY KEY REFERENCES podcasts(id) ON DELETE CASCADE,
                    attemptedAt DATETIME NOT NULL
                );
                CREATE TABLE feed_priority_hint_cache (
                    id INTEGER NOT NULL PRIMARY KEY CHECK(id = 1),
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS listening_stats_refresh_day
                    ON listening_stats (date) WHERE podcastID IS NOT NULL;
                """)
        }
        migrator.registerMigration("v30_episode_feed_extras") { db in
            try db.execute(sql: """
                CREATE TABLE episode_feed_extras (
                    episodeID TEXT NOT NULL PRIMARY KEY REFERENCES episodes(id) ON DELETE CASCADE,
                    transcriptURL TEXT,
                    transcriptFormat TEXT,
                    transcriptJSON TEXT,
                    chaptersURL TEXT,
                    chaptersJSON TEXT
                );
                UPDATE podcasts SET etag = NULL WHERE etag IS NOT NULL
                    AND NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id);
                """)
            // A one-time conditional-GET reset lets already-followed feeds fill in sources on
            // their next ordinary refresh. Do not trigger a separate pass or change priorities.
        }
        migrator.registerMigration("v31_share_links") { db in
            // Filled by ordinary refreshes, or by one fetch of the feed when an item is first shared.
            try db.execute(sql: """
                CREATE TABLE show_share_links (
                    podcastID TEXT NOT NULL PRIMARY KEY REFERENCES podcasts(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    siteURL TEXT,
                    movedFeedURL TEXT,
                    isUnlisted BOOLEAN NOT NULL DEFAULT 0,
                    appleID INTEGER,
                    appleCheckedAt DATETIME,
                    spotifyURL TEXT
                );
                CREATE TABLE episode_share_links (
                    episodeID TEXT NOT NULL PRIMARY KEY REFERENCES episodes(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    guid TEXT,
                    pageURL TEXT,
                    appleURL TEXT,
                    appleCheckedAt DATETIME,
                    spotifyURL TEXT
                );
                """)
        }
        migrator.registerMigration("v32_episode_feed_guid") { db in
            try db.execute(sql: """
                ALTER TABLE episodes ADD COLUMN feedGUID TEXT;
                UPDATE episodes SET feedGUID = (
                    SELECT NULLIF(guid, '') FROM episode_share_links WHERE episodeID = episodes.id
                ) WHERE id IN (SELECT episodeID FROM episode_share_links WHERE guid IS NOT NULL);
                CREATE INDEX episodes_feed_guid ON episodes(podcastID, feedGUID) WHERE feedGUID IS NOT NULL;
                UPDATE podcasts SET etag = NULL WHERE etag IS NOT NULL
                    AND NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id);
                """)
        }
        migrator.registerMigration("v33_download_failure_reason") { db in
            try db.execute(sql: "ALTER TABLE downloads ADD COLUMN failureReason TEXT")
        }
        migrator.registerMigration("v33_feed_refresh_state") { db in
            // `feed_validators` starts empty, so the first refresh reads every feed in full and can
            // fill in publisher IDs before they are needed.
            try db.execute(sql: """
                CREATE TABLE feed_validators (
                    podcastID TEXT NOT NULL PRIMARY KEY REFERENCES podcasts(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    feedURL TEXT NOT NULL,
                    parserVersion INTEGER NOT NULL,
                    etag TEXT,
                    lastModified TEXT,
                    fingerprint TEXT NOT NULL
                );
                CREATE TABLE former_feed_addresses (
                    feedKey TEXT NOT NULL PRIMARY KEY,
                    feedURL TEXT NOT NULL,
                    hasFailed BOOLEAN NOT NULL DEFAULT 0,
                    podcastID TEXT NOT NULL REFERENCES podcasts(id) ON DELETE CASCADE ON UPDATE CASCADE
                );
                CREATE INDEX former_feed_addresses_podcast ON former_feed_addresses(podcastID);
                CREATE INDEX episodes_podcast_audio ON episodes(podcastID, audioURL);
                """)
            let limit = ParsedFeed.latestPlausibleDate()
            try db.execute(sql: """
                UPDATE podcasts SET lastEpisodeDate = (
                    SELECT MAX(publishedDate) FROM episodes WHERE podcastID = podcasts.id AND publishedDate <= ?
                ) WHERE lastEpisodeDate > ?
                """, arguments: [limit, limit])
        }
        migrator.registerMigration("v34_episode_date_indexes") { db in
            // The newest episodes of the library, and each show's new-episode count, without reading every row.
            try db.execute(sql: """
                CREATE INDEX episodes_published ON episodes(publishedDate DESC);
                CREATE INDEX episodes_show_published ON episodes(podcastID, publishedDate DESC, isNew);
                """)
        }
        migrator.registerMigration("v35_icloud_sync") { db in
            // Kept with the library it describes: a new or reset library must not look like one whose shows
            // were all unfollowed.
            try db.execute(sql: """
                CREATE TABLE sync_state (
                    id INTEGER NOT NULL PRIMARY KEY CHECK (id = 1),
                    device TEXT NOT NULL,
                    document BLOB NOT NULL,
                    seen BLOB NOT NULL
                );
                CREATE TABLE sync_positions (
                    episodeID TEXT NOT NULL PRIMARY KEY REFERENCES episodes(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    seconds INTEGER NOT NULL,
                    isFinished BOOLEAN NOT NULL,
                    changedAt INTEGER NOT NULL
                );
                CREATE TABLE sync_auto_queued (
                    episodeID TEXT NOT NULL PRIMARY KEY REFERENCES episodes(id) ON DELETE CASCADE ON UPDATE CASCADE
                );
                """)
        }
        migrator.registerMigration("v36_episode_copies") { db in
            // The next refresh reads every feed in full, which removes the unused copies of its episodes.
            try db.execute(sql: """
                CREATE TABLE episode_former_addresses (
                    episodeID TEXT NOT NULL REFERENCES episodes(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    audioURL TEXT NOT NULL,
                    PRIMARY KEY (episodeID, audioURL)
                ) WITHOUT ROWID;
                DELETE FROM feed_validators;
                """)
        }
        migrator.registerMigration("v37_search_index") { db in
            // Search reads titles from the index, not from the rows, which hold each episode's whole description.
            try db.execute(sql: """
                DROP INDEX episodes_published;
                CREATE INDEX episodes_published ON episodes(publishedDate DESC, podcastID, title, id);
                """)
        }
    }

    // MARK: - v25_seed_smart_playlists

    /// The 5 playlists `SmartPlaylistService` used to compute ad hoc, now rows in `playlists` —
    /// fixed ids so re-running this migration (or opening an older database) never duplicates them.
    private static func seedSmartPlaylists(_ db: Database) throws {
        let defaults: [(id: String, name: String, rule: PlaylistRule)] = [
            ("00000000-0000-0000-0000-000000000001", "Recently Added", .recentlyAdded),
            ("00000000-0000-0000-0000-000000000002", "In Progress", .inProgress),
            ("00000000-0000-0000-0000-000000000003", "Downloaded", .downloaded),
            ("00000000-0000-0000-0000-000000000004", "Unplayed", .unplayed),
            ("00000000-0000-0000-0000-000000000005", "Starred", .starred),
        ]
        for item in defaults {
            try db.execute(
                sql: "INSERT OR IGNORE INTO playlists (id, name, rule) VALUES (?, ?, ?)",
                arguments: [item.id, item.name, item.rule.rawValue]
            )
        }
    }

    // MARK: - v18_uuid_text

    /// Older builds wrote some UUID columns as 16-byte blobs, and today's app reads both forms.
    /// Rewrite blobs as uppercase `uuidString` text so every id compares as text in SQL and
    /// decodes the same way. `UPDATE OR IGNORE` leaves a row alone if its text form already exists.
    static let uuidColumns: [(table: String, column: String)] = [
        ("podcasts", "id"), ("episodes", "id"), ("episodes", "podcastID"),
        ("playback_state", "episodeID"), ("episode_details", "episodeID"),
        ("bookmarks", "id"), ("bookmarks", "episodeID"), ("episode_transcripts", "episodeID"),
    ]

    private static func convertBlobUUIDsToText(_ db: Database) throws {
        let text = """
            substr(hex(%@), 1, 8) || '-' || substr(hex(%@), 9, 4) || '-' || substr(hex(%@), 13, 4) || '-' || \
            substr(hex(%@), 17, 4) || '-' || substr(hex(%@), 21, 12)
            """
        for (table, column) in uuidColumns {
            guard try db.tableExists(table),
                  try db.columns(in: table).contains(where: { $0.name == column }) else { continue }
            let expression = text.replacingOccurrences(of: "%@", with: column)
            try db.execute(sql: """
                UPDATE OR IGNORE \(table) SET \(column) = \(expression)
                WHERE typeof(\(column)) = 'blob' AND length(\(column)) = 16
                """)
        }
    }

    // MARK: - v19_progress

    private static func runProgressBackfill(_ db: Database) throws {
        try db.create(table: "progress", ifNotExists: true) { t in
            t.column("episodeID", .text).primaryKey()
                .references("episodes", column: "id", onDelete: .cascade)
            t.column("position", .double).notNull().defaults(to: 0.0)
            t.column("duration", .double)
            t.column("isFinished", .boolean).notNull().defaults(to: false)
            t.column("updatedAt", .datetime).notNull().defaults(sql: "CURRENT_TIMESTAMP")
        }

        // progress: finished if playback_state.finished OR episodes.played OR the status
        // played bit is set; position = playback_state.position if present, else
        // episodes.playbackPosition.
        let episodes = try Row.fetchAll(db, sql: "SELECT id, duration, playbackPosition, played, status FROM episodes")
        for row in episodes {
            let episodeID: String = row["id"]
            let duration: Double? = row["duration"]
            let playbackPosition: Double = (row["playbackPosition"] as Double?) ?? 0.0
            let played: Bool = (row["played"] as Bool?) ?? false
            let status: Int = (row["status"] as Int?) ?? 0

            var position = playbackPosition
            var isFinished = played || (status & 1) == 1
            var updatedAt = Date()

            if let playbackState = try Row.fetchOne(
                db,
                sql: "SELECT position, finished, updatedAt FROM playback_state WHERE episodeID = ?",
                arguments: [episodeID]
            ) {
                let psPosition: Double? = playbackState["position"]
                let psFinished: Bool? = playbackState["finished"]
                let psUpdatedAt: Date? = playbackState["updatedAt"]
                position = psPosition ?? position
                isFinished = isFinished || (psFinished ?? false)
                updatedAt = psUpdatedAt ?? updatedAt
            }

            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO progress (episodeID, position, duration, isFinished, updatedAt)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [episodeID, position, duration, isFinished, updatedAt]
            )
        }
    }

    /// Rebuilds the part of `queue` backed by `playback_state.queuePosition` — the legacy source
    /// of truth the old app keeps writing to (see `v23_resync_queue`). Only touches rows for
    /// episodes that have a `playback_state` row at all: it clears those, then reinserts them
    /// ordered by the current `queuePosition`, appended after whatever's left (renumbered to
    /// keep `1...n` with no gaps). Rows for episodes with no `playback_state` row — e.g. a
    /// one-time `v20_legacy_import` from the even older `episode_queue` UserDefaults format —
    /// aren't this function's concern and are left exactly as they are.
    private static func runQueueBackfill(_ db: Database) throws {
        try db.create(table: "queue", ifNotExists: true) { t in
            t.column("episodeID", .text).primaryKey()
                .references("episodes", column: "id", onDelete: .cascade)
            t.column("position", .integer).notNull().unique()
        }

        try db.execute(sql: "DELETE FROM queue WHERE episodeID IN (SELECT episodeID FROM playback_state)")

        var nextPosition = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), 0) FROM queue") ?? 0
        let queueRows = try Row.fetchAll(
            db,
            sql: "SELECT episodeID FROM playback_state WHERE queuePosition IS NOT NULL ORDER BY queuePosition ASC"
        )
        for row in queueRows {
            let episodeID: String = row["episodeID"]
            nextPosition += 1
            try db.execute(
                sql: "INSERT OR REPLACE INTO queue (episodeID, position) VALUES (?, ?)",
                arguments: [episodeID, nextPosition]
            )
        }
    }

    // MARK: - v20_legacy_import

    /// Shape of `Podcast` as written by the legacy app (UserDefaults `"saved_podcasts"` and
    /// `Documents/AppData/podcasts.json`), decoded with a plain `JSONDecoder()`. Today's
    /// `Podcast` model adds `createdAt`/`updatedAt`, which aren't in the legacy JSON, so this
    /// mirrors the on-disk shape exactly instead of decoding into the model directly.
    private struct LegacyPodcast: Decodable {
        var id: UUID
        var title: String
        var cleanTitle: String
        var author: String
        var description: String
        var feedURL: URL
        var artworkURL: URL?
        var autoAddToQueue: Bool
        var notificationsEnabled: Bool
        var lastEpisodeDate: Date?
        var etag: String?
        var lastFetched: Date?
    }

    /// Only the `id` is needed to reconstruct queue order; `Decodable` ignores the rest of the
    /// legacy episode JSON's keys.
    private struct LegacyQueuedEpisodeID: Decodable {
        var id: UUID
    }

    /// Only `dailyLogs` fits the `listening_stats` table, which requires a `date` per row.
    /// `totalListeningTime`, `perPodcast`, the streak counters, `lastListenedDate` and
    /// `episodesCompleted` are aggregates that don't have a single day to attach to and are
    /// intentionally not imported — see the final report for this gap.
    private struct LegacyListeningStats: Decodable {
        struct DailyLog: Decodable {
            var dateString: String
            var seconds: TimeInterval
        }
        var dailyLogs: [DailyLog]
    }

    private static func runLegacyImport(_ db: Database, legacy: LegacyInput?) throws {
        try db.create(table: "listening_stats", ifNotExists: true) { t in
            t.column("id", .text).primaryKey().notNull()
            t.column("date", .text).notNull()
            t.column("podcastID", .text)
            t.column("seconds", .double).notNull().defaults(to: 0.0)
        }
        try db.create(table: "settings", ifNotExists: true) { t in
            t.column("key", .text).primaryKey().notNull()
            t.column("value", .text).notNull()
        }

        guard let legacy else { return }

        // Keep every legacy source verbatim, so nothing is lost even where the import below
        // can't map it (e.g. per-podcast totals and streaks in listening_stats.json).
        let sources: [(String, Data?)] = [
            ("legacy.saved_podcasts", legacy.savedPodcastsData),
            ("legacy.podcasts_json", legacy.appDataPodcastsData),
            ("legacy.episode_queue", legacy.episodeQueueData),
            ("legacy.listening_stats_json", legacy.listeningStatsData),
        ]
        for (key, data) in sources {
            guard let data else { continue }
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)",
                arguments: [key, data.base64EncodedString()]
            )
        }

        // A source that doesn't decode is skipped rather than failing the migration:
        // the store must still open, and the raw copy above is kept.
        try importSubscriptions(legacy, into: db)
        try importQueue(legacy, into: db)
        try importListeningStats(legacy, into: db)
        try importLastPlayedEpisode(legacy, into: db)
    }

    /// Subscriptions from `saved_podcasts` + `podcasts.json`, not already in `podcasts`
    /// (matched on `feedURL`, which is UNIQUE on that table, so `INSERT OR IGNORE` is enough —
    /// this also naturally de-duplicates the overlap between the two legacy sources).
    private static func importSubscriptions(_ legacy: LegacyInput, into db: Database) throws {
        var podcasts: [LegacyPodcast] = []
        if let data = legacy.savedPodcastsData {
            podcasts += (try? JSONDecoder().decode([LegacyPodcast].self, from: data)) ?? []
        }
        if let data = legacy.appDataPodcastsData {
            podcasts += (try? JSONDecoder().decode([LegacyPodcast].self, from: data)) ?? []
        }

        for podcast in podcasts {
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO podcasts
                        (id, title, author, description, feedURL, artworkURL, autoAddToQueue,
                         notificationsEnabled, lastEpisodeDate, etag, lastFetched, cleanTitle)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    podcast.id.uuidString, podcast.title, podcast.author, podcast.description,
                    podcast.feedURL.absoluteString, podcast.artworkURL?.absoluteString,
                    podcast.autoAddToQueue, podcast.notificationsEnabled,
                    podcast.lastEpisodeDate, podcast.etag, podcast.lastFetched, podcast.cleanTitle
                ]
            )
        }
    }

    /// Queue entries from `episode_queue`, appended after the existing queue, in file order,
    /// skipping any episode that doesn't exist (or is already queued).
    private static func importQueue(_ legacy: LegacyInput, into db: Database) throws {
        guard let data = legacy.episodeQueueData else { return }
        guard let entries = try? JSONDecoder().decode([LegacyQueuedEpisodeID].self, from: data) else { return }

        var nextPosition = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), 0) FROM queue") ?? 0
        for entry in entries {
            let episodeIDString = entry.id.uuidString
            let episodeExists = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM episodes WHERE id = ?)", arguments: [episodeIDString]
            ) ?? false
            guard episodeExists else { continue }

            let alreadyQueued = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM queue WHERE episodeID = ?)", arguments: [episodeIDString]
            ) ?? false
            guard !alreadyQueued else { continue }

            nextPosition += 1
            try db.execute(
                sql: "INSERT INTO queue (episodeID, position) VALUES (?, ?)",
                arguments: [episodeIDString, nextPosition]
            )
        }
    }

    /// Day-level listening stats from `listening_stats.json`, decoded with `.iso8601` per the
    /// fixture README (the reduced `LegacyListeningStats` shape here only needs `dailyLogs`,
    /// which don't contain dates to decode, but the strategy is set for fidelity with the spec).
    private static func importListeningStats(_ legacy: LegacyInput, into db: Database) throws {
        guard let data = legacy.listeningStatsData else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let stats = try? decoder.decode(LegacyListeningStats.self, from: data) else { return }

        for log in stats.dailyLogs {
            try db.execute(
                sql: "INSERT INTO listening_stats (id, date, podcastID, seconds) VALUES (?, ?, NULL, ?)",
                arguments: [UUID().uuidString, log.dateString, log.seconds]
            )
        }
    }

    private static func importLastPlayedEpisode(_ legacy: LegacyInput, into db: Database) throws {
        guard let episodeID = legacy.lastPlayedEpisodeID else { return }
        try db.execute(
            sql: "INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)",
            arguments: ["lastPlayedEpisodeID", episodeID.uuidString]
        )
    }

    // MARK: - v22_downloads

    private static func runDownloadsBackfill(_ db: Database) throws {
        try db.create(table: "downloads", ifNotExists: true) { t in
            t.column("episodeID", .text).primaryKey()
                .references("episodes", column: "id", onDelete: .cascade)
            t.column("relativePath", .text).notNull()
            t.column("byteCount", .integer)
            t.column("state", .text).notNull().defaults(to: DownloadState.done.rawValue)
            t.column("updatedAt", .datetime).notNull().defaults(sql: "CURRENT_TIMESTAMP")
        }

        let rows = try Row.fetchAll(db, sql: "SELECT id, localFileURL FROM episodes WHERE localFileURL IS NOT NULL")
        for row in rows {
            let episodeID: String = row["id"]
            let localFileURL: String? = row["localFileURL"]
            guard let localFileURL, !localFileURL.isEmpty,
                  let relativePath = Self.relativeDownloadPath(from: localFileURL) else { continue }

            try db.execute(
                sql: "INSERT OR REPLACE INTO downloads (episodeID, relativePath, state) VALUES (?, ?, ?)",
                arguments: [episodeID, relativePath, DownloadState.done.rawValue]
            )
        }
    }

    /// Strips everything up to and including `Documents/` from an absolute (or already
    /// app-container-relative) file path, e.g. `Documents/Downloads/<id>.mp3` becomes
    /// `Downloads/<id>.mp3`. Returns `nil` when there's no `Documents/` segment to anchor on.
    private static func relativeDownloadPath(from localFileURL: String) -> String? {
        let marker = "Documents/"
        guard let range = localFileURL.range(of: marker) else { return nil }
        let relative = String(localFileURL[range.upperBound...])
        return relative.isEmpty ? nil : relative
    }
}
