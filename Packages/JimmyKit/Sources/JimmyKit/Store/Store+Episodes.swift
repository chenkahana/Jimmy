import Foundation
import GRDB

/// Podcast detail, episode rows, and episode detail: the one place these screens read episodes
/// (joined with progress/queue/download state), mark played/unplayed, and read/write bookmarks,
/// transcripts, and chapters — all on the existing legacy tables (`episodes`, `progress`, `queue`,
/// `downloads`, `bookmarks`, `episode_transcripts`, `episode_details.chaptersJSON`).
nonisolated extension Store {
    /// One episode by id, or `nil` if it doesn't exist (e.g. deleted since a cached navigation
    /// target was captured).
    public func episode(id: UUID) async throws -> Episode? {
        try await pool.read { db in try Episode.fetchOne(db, key: id.uuidString) }
    }

    /// An async sequence of `podcastID`'s episodes — or, with `podcastID` nil, every episode
    /// across the whole library (newest first, for the Library screen's flat episode list) —
    /// each joined with its progress, queue membership, and download state. Re-emitted whenever
    /// any of those change.
    public func observeEpisodes(podcastID: UUID?) -> AsyncValueObservation<[EpisodeListItem]> {
        ValueObservation
            .tracking { db in try Self.fetchEpisodeListItems(podcastID: podcastID, db: db) }
            .values(in: pool)
    }

    /// The queued episodes in play order, with progress, downloads, and their owners' artwork.
    public func observeQueueItems() -> AsyncValueObservation<[EpisodeListItem]> {
        ValueObservation.tracking { db in
            let items = try Self.wrapAsListItems(Self.fetchQueueEpisodes(db), db: db)
            guard !items.isEmpty else { return items }
            // This is a Queue-only read. Library excludes retained, unfollowed owners by design.
            let owners = try Row.fetchAll(db, sql: """
                SELECT DISTINCT p.id, p.artworkURL
                FROM podcasts p JOIN episodes e ON p.id = e.podcastID
                JOIN queue q ON q.episodeID = e.id
                WHERE p.artworkURL IS NOT NULL
                """)
            let artwork = Dictionary(uniqueKeysWithValues: owners.compactMap { row -> (UUID, URL)? in
                guard let id = UUID(uuidString: row["id"]),
                      let url = URL(string: row["artworkURL"]) else { return nil }
                return (id, url)
            })
            return items.map { item in
                var item = item
                item.queueOwnerArtworkURL = item.episode.podcastID.flatMap { artwork[$0] }
                return item
            }
        }
        .values(in: pool)
    }

    /// The cover of the show that stores `episodeID`, whether it's followed or kept only for Queue.
    /// Nil when the episode isn't saved or its show has no cover.
    public func ownerArtworkURL(episodeID: UUID) async throws -> URL? {
        try await pool.read { db in
            try String.fetchOne(db, sql: """
                SELECT p.artworkURL FROM episodes e JOIN podcasts p ON p.id = e.podcastID WHERE e.id = ?
                """, arguments: [episodeID.uuidString]).flatMap(URL.init(string:))
        }
    }

    private static func fetchEpisodeListItems(podcastID: UUID?, db: Database) throws -> [EpisodeListItem] {
        let episodes: [Episode]
        if let podcastID {
            episodes = try Episode
                .filter(Column("podcastID") == podcastID.uuidString)
                .filter(sql: "NOT EXISTS (SELECT 1 FROM suppressed_episode_aliases WHERE aliasID = episodes.id)")
                .order(Column("publishedDate").desc)
                .fetchAll(db)
        } else {
            episodes = try Episode.fetchAll(db, sql: """
                SELECT episodes.* FROM episodes
                WHERE NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = episodes.podcastID)
                AND NOT EXISTS (SELECT 1 FROM suppressed_episode_aliases WHERE aliasID = episodes.id)
                ORDER BY publishedDate DESC
                """)
        }
        return try wrapAsListItems(episodes, db: db)
    }

    /// Joins `episodes` with their progress, queue membership, and download state — the common
    /// tail of `fetchEpisodeListItems` above and `Store+Playlists.swift`'s rule-filtered fetches,
    /// which only differ in which episodes they start from.
    static func wrapAsListItems(_ episodes: [Episode], db: Database) throws -> [EpisodeListItem] {
        guard !episodes.isEmpty else { return [] }

        let episodeIDStrings = episodes.map(\.id.uuidString)
        let progressByID = Dictionary(
            uniqueKeysWithValues: try Progress
                .filter(episodeIDStrings.contains(Column("episodeID")))
                .fetchAll(db)
                .map { ($0.episodeID, $0) }
        )
        let queuedIDs = Set(
            try QueueEntry
                .filter(episodeIDStrings.contains(Column("episodeID")))
                .fetchAll(db)
                .map(\.episodeID)
        )
        let downloadStateByID = Dictionary(
            uniqueKeysWithValues: try Download
                .filter(episodeIDStrings.contains(Column("episodeID")))
                .fetchAll(db)
                .map { ($0.episodeID, $0.state) }
        )

        return episodes.map { episode in
            EpisodeListItem(
                episode: episode,
                progress: progressByID[episode.id],
                isQueued: queuedIDs.contains(episode.id),
                downloadState: downloadStateByID[episode.id]
            )
        }
    }

    // MARK: - New

    /// Clears a visible episode only if the stored row still belongs to the viewed show.
    /// Legacy enclosure IDs can collide across feeds; a restore can also replace the row.
    public func markEpisodeSeen(_ episodeID: UUID, podcastID: UUID) async throws {
        try await pool.write { db in
            try db.execute(sql: "UPDATE episodes SET isNew = 0 WHERE id = ? AND podcastID = ? AND isNew IS NOT 0",
                           arguments: [episodeID.uuidString, podcastID.uuidString])
        }
    }

    /// Clears every episode's `isNew` flag, which removes Library's new-episode badges. Progress and
    /// played state stay as they are, and episodes inserted later arrive new again.
    ///
    /// - Returns: How many episodes were new.
    @discardableResult
    public func markAllEpisodesSeen() async throws -> Int {
        try await pool.write { db in
            try db.execute(sql: "UPDATE episodes SET isNew = 0 WHERE isNew IS NOT 0")
            return db.changesCount
        }
    }

    // MARK: - Played / unplayed

    /// Marks `episodeID` played. Creates a zeroed `Progress` row if none exists yet; otherwise
    /// only flips `isFinished` — position is left exactly as it is, matching today's "mark
    /// played" toggle, which doesn't touch playback position either.
    public func markPlayed(_ episodeID: UUID) async throws {
        try await setFinished(episodeID, isFinished: true)
    }

    public func markUnplayed(_ episodeID: UUID) async throws {
        try await setFinished(episodeID, isFinished: false)
    }

    /// Writes one action of an imported history only if the episode's progress row is still
    /// `observed`, the row the import planned from (nil for none), and isn't finished. The check
    /// and the write share one transaction, so any playback save that landed since the import read
    /// the row wins, whenever that save was made.
    /// - Returns: whether it wrote.
    @discardableResult
    public func applyImportedHistory(_ action: HistoryAction, expecting observed: Progress?) async throws -> Bool {
        try await pool.write { db in
            let current = try Progress.fetchOne(db, key: action.episodeID.uuidString)
            guard current == observed, current?.isFinished != true else { return false }
            switch action {
            case .markPlayed(let episodeID):
                var progress = current ?? Progress(episodeID: episodeID, position: 0)
                progress.isFinished = true
                progress.updatedAt = Date()
                try progress.save(db)
            case .saveProgress(let progress):
                try progress.save(db)
            }
            return true
        }
    }

    private func setFinished(_ episodeID: UUID, isFinished: Bool) async throws {
        try await pool.write { db in
            var progress = try Progress.fetchOne(db, key: episodeID.uuidString)
                ?? Progress(episodeID: episodeID, position: 0)
            progress.isFinished = isFinished
            progress.updatedAt = Date()
            try progress.save(db)
        }
    }

    // MARK: - Bookmarks (table: bookmarks)

    public func bookmarks(for episodeID: UUID) async throws -> [Bookmark] {
        try await pool.read { db in
            try Bookmark
                .filter(Column("episodeID") == episodeID.uuidString)
                .order(Column("timestamp"))
                .fetchAll(db)
        }
    }

    @discardableResult
    public func addBookmark(episodeID: UUID, timestamp: TimeInterval, note: String = "") async throws -> Bookmark {
        let bookmark = Bookmark(episodeID: episodeID, timestamp: timestamp, note: note)
        try await pool.write { db in try bookmark.insert(db) }
        return bookmark
    }

    public func deleteBookmark(_ id: UUID) async throws {
        _ = try await pool.write { db in try Bookmark.deleteOne(db, key: id.uuidString) }
    }

    // MARK: - Transcript (table: episode_transcripts)
    //
    // Not a `FetchableRecord`/`PersistableRecord` conformance: the stored row allows a `NULL`
    // `transcriptURL`, while `Transcript.url` is non-optional (a transcript is only ever saved
    // after fetching it from somewhere) — a plain row read/write sidesteps that mismatch.

    public func transcript(for episodeID: UUID) async throws -> Transcript? {
        try await pool.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT transcriptURL, format, segmentsJSON FROM episode_transcripts WHERE episodeID = ?",
                arguments: [episodeID.uuidString]
            ) else { return nil }

            let urlString: String? = row["transcriptURL"]
            guard let urlString, let url = URL(string: urlString) else { return nil }
            let format = TranscriptFormat(rawValue: row["format"] ?? "srt") ?? .srt
            let segmentsJSON: String = row["segmentsJSON"] ?? "[]"
            let segments = segmentsJSON.data(using: .utf8)
                .flatMap { try? JSONDecoder().decode([TranscriptSegment].self, from: $0) }
            return Transcript(episodeID: episodeID, url: url, format: format, segments: segments)
        }
    }

    public func saveTranscript(_ transcript: Transcript) async throws {
        let data = try JSONEncoder().encode(transcript.segments ?? [])
        let json = String(data: data, encoding: .utf8) ?? "[]"
        try await pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO episode_transcripts (episodeID, transcriptURL, format, segmentsJSON, fetchedAt)
                    VALUES (?, ?, ?, ?, CURRENT_TIMESTAMP)
                    ON CONFLICT(episodeID) DO UPDATE SET
                        transcriptURL = excluded.transcriptURL, format = excluded.format,
                        segmentsJSON = excluded.segmentsJSON, fetchedAt = CURRENT_TIMESTAMP
                    """,
                arguments: [
                    transcript.episodeID.uuidString, transcript.url.absoluteString,
                    transcript.format.rawValue, json,
                ]
            )
        }
    }

    // MARK: - Chapters (table: episode_details, column: chaptersJSON)

    public func chapters(for episodeID: UUID) async throws -> [Chapter] {
        try await pool.read { db in
            guard let json = try String.fetchOne(
                db, sql: "SELECT chaptersJSON FROM episode_details WHERE episodeID = ?", arguments: [episodeID.uuidString]
            ), let data = json.data(using: .utf8) else { return [] }
            return (try? JSONDecoder().decode([Chapter].self, from: data)) ?? []
        }
    }

    public func saveChapters(_ chapters: [Chapter], for episodeID: UUID) async throws {
        let data = try JSONEncoder().encode(chapters)
        let json = String(data: data, encoding: .utf8) ?? "[]"
        try await pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO episode_details (episodeID, fullDescription, chaptersJSON, updatedAt)
                    VALUES (?, '', ?, CURRENT_TIMESTAMP)
                    ON CONFLICT(episodeID) DO UPDATE SET chaptersJSON = excluded.chaptersJSON, updatedAt = CURRENT_TIMESTAMP
                    """,
                arguments: [episodeID.uuidString, json]
            )
        }
    }
}
