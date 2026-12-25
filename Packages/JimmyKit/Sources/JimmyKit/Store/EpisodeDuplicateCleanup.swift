import GRDB

/// Existing rows are kept intact. The alias only suppresses the second Library listing, so
/// a saved episode ID, download file, or prior backup never loses the underlying record.
nonisolated enum EpisodeDuplicateCleanup {
    static func register(on migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v33_episode_duplicate_aliases") { db in
            try db.execute(sql: """
                CREATE TABLE episode_duplicate_aliases (
                    aliasID TEXT NOT NULL PRIMARY KEY REFERENCES episodes(id) ON DELETE CASCADE,
                    canonicalID TEXT NOT NULL REFERENCES episodes(id) ON DELETE CASCADE,
                    CHECK (aliasID <> canonicalID)
                );
                CREATE INDEX episode_duplicate_aliases_canonical ON episode_duplicate_aliases(canonicalID);

                CREATE VIEW episode_has_listener_state AS
                    SELECT e.id FROM episodes e WHERE COALESCE(e.played, 0) <> 0 OR e.starred <> 0
                        OR COALESCE(e.status, 0) <> 0 OR COALESCE(e.playbackPosition, 0) <> 0
                        OR e.localFileURL IS NOT NULL
                    UNION SELECT episodeID FROM progress
                    UNION SELECT episodeID FROM queue
                    UNION SELECT episodeID FROM bookmarks
                    UNION SELECT episodeID FROM downloads
                    UNION SELECT episodeID FROM queue_retained_episodes
                    UNION SELECT episodeID FROM playback_state WHERE position <> 0 OR finished <> 0 OR queuePosition IS NOT NULL
                    UNION SELECT value FROM settings WHERE key = 'lastPlayedEpisodeID';

                CREATE VIEW suppressed_episode_aliases AS
                    SELECT a.aliasID, a.canonicalID FROM episode_duplicate_aliases a
                    JOIN episodes alias ON alias.id = a.aliasID
                    JOIN episodes canonical ON canonical.id = a.canonicalID AND canonical.podcastID = alias.podcastID
                    WHERE NOT EXISTS (SELECT 1 FROM episode_has_listener_state s WHERE s.id = a.aliasID);
                """)
            try Self.backfill(db)
        }
    }

    /// Match only two existing remote episodes within the same show and with the same exact
    /// publication timestamp. If both have GUIDs they must agree. With a missing GUID, exact
    /// positive duration is required too. Title alone is not a safe fallback, even within a show.
    /// Keep both visible if both have state. Otherwise prefer the stateful ID, then the seen row,
    /// then the more recent enclosure. Do not alter any media URLs, flags, or child rows here.
    static func backfill(_ db: Database) throws {
        try db.execute(sql: """
            WITH candidates AS (
                SELECT e.id, e.podcastID, e.publishedDate, e.audioURL, e.feedGUID,
                    e.duration, e.fetchedAt, e.isNew,
                    lower(trim(replace(replace(replace(replace(replace(e.title, char(9), ' '),
                        char(10), ' '), '  ', ' '), '  ', ' '), '  ', ' '))) AS titleKey
                FROM episodes e
                WHERE e.publishedDate IS NOT NULL AND (e.audioURL LIKE 'https://%' OR e.audioURL LIKE 'http://%')
                    AND NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = e.podcastID)
            ), pairs AS (
                SELECT podcastID, titleKey, publishedDate
                FROM candidates WHERE titleKey <> ''
                GROUP BY podcastID, titleKey, publishedDate
                HAVING COUNT(*) = 2
            ), eligible AS (
                SELECT a.*, EXISTS (SELECT 1 FROM episode_has_listener_state s WHERE s.id = a.id) AS hasState
                FROM pairs p
                JOIN candidates a USING (podcastID, titleKey, publishedDate)
                JOIN candidates b ON b.podcastID = a.podcastID AND b.titleKey = a.titleKey
                    AND b.publishedDate = a.publishedDate AND b.id <> a.id
                WHERE a.audioURL <> b.audioURL AND (
                    (a.feedGUID IS NOT NULL AND a.feedGUID = b.feedGUID) OR
                    ((a.feedGUID IS NULL OR b.feedGUID IS NULL) AND a.duration > 0 AND a.duration = b.duration)
                )
            ), ranked AS (
                SELECT id, hasState, ROW_NUMBER() OVER episodePair AS rank,
                       FIRST_VALUE(id) OVER episodePair AS canonicalID
                FROM eligible
                WINDOW episodePair AS (PARTITION BY podcastID, titleKey, publishedDate
                    ORDER BY hasState DESC, (isNew IS 0) DESC, fetchedAt DESC, id)
            )
            INSERT INTO episode_duplicate_aliases(aliasID, canonicalID)
            SELECT id, canonicalID FROM ranked WHERE rank = 2 AND hasState = 0
            ON CONFLICT(aliasID) DO NOTHING;
            """)
    }
}
