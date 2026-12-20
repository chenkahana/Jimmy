import Foundation
import GRDB

nonisolated extension Store {
    public struct FeedPrioritySnapshot: Sendable {
        public let evidence: [UUID: FeedRefreshEvidence]
        public let lastDispatch: [UUID: Date]
        public let hintCache: FeedPriorityHintCache?

        public init(evidence: [UUID: FeedRefreshEvidence], lastDispatch: [UUID: Date] = [:],
                    hintCache: FeedPriorityHintCache? = nil) {
            self.evidence = evidence
            self.lastDispatch = lastDispatch
            self.hintCache = hintCache
        }
    }

    /// Read a bounded, device-local aggregate, never raw episode or progress history. For
    /// example, an imported "played" flag set today is not proof of today's listening.
    public func feedPrioritySnapshot(now: Date = Date(), calendar: Calendar = .current) async throws -> FeedPrioritySnapshot {
        let today = calendar.startOfDay(for: now)
        let recent = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let window = calendar.date(byAdding: .day, value: -27, to: today) ?? today
        let recentDay = Self.dayString(recent, timeZone: calendar.timeZone)
        let firstDay = Self.dayString(window, timeZone: calendar.timeZone)
        let lastDay = Self.dayString(today, timeZone: calendar.timeZone)

        return try await pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                WITH daily AS (
                    SELECT podcastID, date, SUM(seconds) AS seconds
                    FROM listening_stats
                    WHERE date BETWEEN ? AND ? AND podcastID IS NOT NULL AND seconds > 0
                    GROUP BY podcastID, date
                ), listening AS (
                    SELECT podcastID,
                           SUM(CASE WHEN date >= ? THEN seconds ELSE 0 END) AS recentSeconds,
                           SUM(CASE WHEN seconds >= 60 THEN 1 ELSE 0 END) AS activeDays
                    FROM daily GROUP BY podcastID
                ), queued AS (
                    SELECT episodes.podcastID, COUNT(*) AS episodesQueued
                    FROM queue JOIN episodes ON queue.episodeID = episodes.id
                    WHERE episodes.podcastID IS NOT NULL GROUP BY episodes.podcastID
                )
                SELECT podcasts.id, listening.recentSeconds, listening.activeDays, queued.episodesQueued,
                       feed_refresh_attempts.attemptedAt
                FROM podcasts
                LEFT JOIN listening ON listening.podcastID = podcasts.id
                LEFT JOIN queued ON queued.podcastID = podcasts.id
                LEFT JOIN feed_refresh_attempts ON feed_refresh_attempts.podcastID = podcasts.id
                WHERE NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id)
                  AND (LOWER(podcasts.feedURL) LIKE 'https://%' OR LOWER(podcasts.feedURL) LIKE 'http://%')
                """, arguments: [firstDay, lastDay, recentDay])
            var evidence: [UUID: FeedRefreshEvidence] = [:]
            var lastDispatch: [UUID: Date] = [:]
            for row in rows {
                let id = try StoredUUID.decode(row["id"], column: "podcasts.id")
                evidence[id] = FeedRefreshEvidence(queuedEpisodes: row["episodesQueued"] ?? 0,
                                                   recentListeningSeconds: row["recentSeconds"] ?? 0,
                                                   activeDays: row["activeDays"] ?? 0)
                lastDispatch[id] = row["attemptedAt"]
            }
            let data = try? Data.fetchOne(db, sql: "SELECT payload FROM feed_priority_hint_cache WHERE id = 1")
            let hints = data.flatMap { try? JSONDecoder().decode(FeedPriorityHintCache.self, from: $0) }
            return FeedPrioritySnapshot(evidence: evidence, lastDispatch: lastDispatch, hintCache: hints)
        }
    }

    public func saveFeedPriorityHintCache(_ cache: FeedPriorityHintCache?) async throws {
        let payload = try cache.map { try JSONEncoder().encode($0) }
        try await pool.write { db in
            if let payload {
                try db.execute(sql: "INSERT OR REPLACE INTO feed_priority_hint_cache VALUES (1, ?)", arguments: [payload])
            } else {
                try db.execute(sql: "DELETE FROM feed_priority_hint_cache")
            }
        }
    }

    /// Track admitted work, not success. A not-modified or failed feed still had a turn.
    /// Avoid re-creating a ledger row if a show was unfollowed while its refresh was running.
    public func recordFeedDispatch(_ ids: [UUID], at date: Date = Date()) async throws {
        guard !ids.isEmpty else { return }
        try await pool.write { db in
            for id in ids {
                try db.execute(sql: """
                    INSERT INTO feed_refresh_attempts (podcastID, attemptedAt)
                    SELECT id, ? FROM podcasts WHERE id = ?
                      AND NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id)
                    ON CONFLICT(podcastID) DO UPDATE SET attemptedAt = excluded.attemptedAt
                    """, arguments: [date, id.uuidString])
            }
        }
    }
}
