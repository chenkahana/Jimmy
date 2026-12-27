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

    /// An async sequence of one episode as stored, re-emitted when it changes; `nil` while it isn't stored.
    public func observeEpisode(id: UUID) -> AsyncValueObservation<Episode?> {
        ValueObservation
            .tracking { db in try Episode.fetchOne(db, key: id.uuidString) }
            .removeDuplicates()
            .values(in: pool)
    }

    /// An async sequence of `podcastID`'s episodes, newest first, each joined with its progress,
    /// queue membership, and download state. Emits again whenever any of those change. Lists across
    /// shows are in `Store+LibraryLists.swift`; the whole library is too much to read on every change.
    ///
    /// The episodes, with their long descriptions, and what the listener did with them are read apart. So the
    /// position saved every few seconds during playback doesn't read every episode of the show again.
    public func observeEpisodes(podcastID: UUID) -> AsyncThrowingStream<[EpisodeListItem], any Error> {
        let pool = pool
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                let (changes, input) = AsyncThrowingStream<ShowChange, any Error>.makeStream()
                let readers = [
                    Task {
                        do {
                            let observation = ValueObservation
                                .tracking { db in try Self.episodesRequest(podcastID: podcastID).fetchAll(db) }
                                .removeDuplicates()
                            for try await episodes in observation.values(in: pool) { input.yield(.episodes(episodes)) }
                        } catch {
                            input.finish(throwing: error)
                        }
                    },
                    Task {
                        do {
                            let observation = ValueObservation
                                .tracking { db in try EpisodeStates(podcastID: podcastID, db: db) }
                                .removeDuplicates()
                            for try await states in observation.values(in: pool) { input.yield(.states(states)) }
                        } catch {
                            input.finish(throwing: error)
                        }
                    },
                ]
                defer { readers.forEach { $0.cancel() } }

                var episodes: [Episode]?
                var states: EpisodeStates?
                do {
                    for try await change in changes {
                        switch change {
                        case .episodes(let new): episodes = new
                        case .states(let new): states = new
                        }
                        if let episodes, let states { continuation.yield(states.items(for: episodes)) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private nonisolated enum ShowChange: Sendable {
        case episodes([Episode])
        case states(EpisodeStates)
    }

    static func episodesRequest(podcastID: UUID) -> QueryInterfaceRequest<Episode> {
        Episode.filter(Column("podcastID") == podcastID.uuidString).order(Column("publishedDate").desc)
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

    /// Joins `episodes` with their progress, queue membership, and download state, for lists that
    /// aren't one show's, such as those in `Store+LibraryLists.swift`.
    static func wrapAsListItems(_ episodes: [Episode], db: Database) throws -> [EpisodeListItem] {
        guard !episodes.isEmpty else { return [] }
        let isListed = episodes.map(\.id.uuidString).contains(Column("episodeID"))
        return try EpisodeStates(
            progress: Progress.filter(isListed).fetchAll(db),
            queue: QueueEntry.filter(isListed).fetchAll(db),
            downloads: Download.filter(isListed).fetchAll(db)
        ).items(for: episodes)
    }

    /// What the listener did with some episodes.
    nonisolated struct EpisodeStates: Sendable, Equatable {
        private let progress: [UUID: Progress]
        private let queuedIDs: Set<UUID>
        private let downloads: [UUID: DownloadState]

        init(progress: [Progress], queue: [QueueEntry], downloads: [Download]) {
            self.progress = Dictionary(uniqueKeysWithValues: progress.map { ($0.episodeID, $0) })
            queuedIDs = Set(queue.map(\.episodeID))
            self.downloads = Dictionary(uniqueKeysWithValues: downloads.map { ($0.episodeID, $0.state) })
        }

        init(podcastID: UUID, db: Database) throws {
            let isOfShow = "episodeID IN (SELECT id FROM episodes WHERE podcastID = ?)"
            let show: StatementArguments = [podcastID.uuidString]
            self.init(
                progress: try Progress.filter(sql: isOfShow, arguments: show).fetchAll(db),
                queue: try QueueEntry.filter(sql: isOfShow, arguments: show).fetchAll(db),
                downloads: try Download.filter(sql: isOfShow, arguments: show).fetchAll(db)
            )
        }

        func items(for episodes: [Episode]) -> [EpisodeListItem] {
            episodes.map { episode in
                EpisodeListItem(
                    episode: episode,
                    progress: progress[episode.id],
                    isQueued: queuedIDs.contains(episode.id),
                    downloadState: downloads[episode.id]
                )
            }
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
