import Foundation
import GRDB

/// What a sync leaves to do outside the database.
public nonisolated struct SyncResult: Sendable {
    /// To write to iCloud. Nil if it has the same already.
    public var upload: Data?
    public var showsToFollow: [URL] = []
    public var showsToUnfollow: [UUID] = []
    /// Feeds of unfollowed shows with a queued episode that isn't on this device.
    public var feedsWithQueuedEpisodes: [URL] = []
    /// Where another device is in the episode loaded here. The database has it already.
    public var loadedEpisodeProgress: Progress?
    public var changedQueue = false
}

/// iCloud sync of the followed shows, the Queue and episode progress. See `SyncDocument` for how devices agree.
///
/// Changes made on this device are found by comparing the library with how the last sync left it, so nothing
/// else has to report them. All of it happens in one write: a change made meanwhile is either in this sync or
/// found by the next.
nonisolated extension Store {
    /// - Parameters:
    ///   - data: What iCloud has now.
    ///   - loadedEpisodeID: The episode in the player. While it plays, this device decides where it is.
    ///   - savesPlayingPlace: Whether other devices should get the place in the playing episode now. It changes
    ///     all the time, so two devices that play would otherwise answer each other without end.
    ///   - hasNewEpisodes: Whether to look again for episodes that weren't on this device last time.
    public func sync(
        with data: Data?, loadedEpisodeID: UUID? = nil, isPlaying: Bool = false, savesPlayingPlace: Bool = true,
        hasNewEpisodes: Bool = true, now: Date = Date()
    ) async throws -> SyncResult {
        let remote: SyncDocument?
        do {
            remote = try data.map { try SyncDocument(data: $0) }
        } catch SyncDocument.DataError.newerVersion {
            throw SyncDocument.DataError.newerVersion
        } catch {
            // Unreadable, so there is nothing in it to keep. This device's copy replaces it.
            remote = nil
        }
        let playingID = isPlaying ? loadedEpisodeID : nil
        return try await pool.write { db in
            var sync = try LibrarySync(db: db, now: now)
            try sync.findLocalChanges(except: savesPlayingPlace ? nil : playingID)
            try sync.merge(remote)
            var result = SyncResult()
            try sync.locateMissingEpisodes(always: hasNewEpisodes)
            let moved = try sync.applyPositions(playingID: playingID)
            result.loadedEpisodeProgress = moved.first { $0.episodeID == loadedEpisodeID }
            result.changedQueue = try sync.applyQueue(playingID: playingID)
            sync.compareShows(&result)

            let written = try sync.document.written()
            if remote?.trimmed() != written.document { result.upload = written.data }
            try sync.save(written.data)
            return result
        }
    }

    /// Forgets what was synced, as on a device that never did. The library stays.
    public func forgetSync() async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM sync_state; DELETE FROM sync_positions; DELETE FROM sync_auto_queued")
        }
    }

    /// Those of `episodeIDs` that were played, or left the Queue, on another device before they arrived on this one.
    public func episodesDoneElsewhere(_ episodeIDs: [UUID]) async throws -> Set<UUID> {
        try await pool.read { db in
            guard !episodeIDs.isEmpty, let sync = try LibrarySync.saved(db) else { return [] }
            let indexes = sync.document.showIndexes
            var done = Set<UUID>()
            for episode in try LibrarySync.episodes(db, where: "e.id IN (\(databaseQuestionMarks(count: episodeIDs.count)))",
                                                    arguments: StatementArguments(episodeIDs.map(\.uuidString))) {
                guard let show = indexes[episode.feedKey].map({ sync.document.shows[$0].id }) else { continue }
                let ids = episode.keys.map { SyncDocument.EpisodeID(show: show, key: $0) }
                if ids.contains(where: { sync.document.queue[$0]?.isQueued == false || sync.document.positions[$0]?.isFinished == true }) {
                    done.insert(episode.id)
                }
            }
            return done
        }
    }

    /// Adds a refreshed show's new episode to the end of the queue. Unlike `enqueue`, this isn't the listener's choice.
    public func enqueueAutomatically(_ episodeID: UUID) async throws {
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO queue (episodeID, position) SELECT ?, COALESCE(MAX(position), 0) + 1 FROM queue
                """, arguments: [episodeID.uuidString])
            try db.execute(sql: "INSERT OR IGNORE INTO sync_auto_queued (episodeID) VALUES (?)", arguments: [episodeID.uuidString])
        }
    }

    /// Whether the last sync says that the show at `feedURL` is not followed any more.
    public func isUnfollowedElsewhere(_ feedURL: URL) async throws -> Bool {
        try await pool.read { db in
            guard let document = try LibrarySync.saved(db)?.document,
                  let index = document.showIndexes[FeedURLNormalizer.key(for: feedURL)] else { return false }
            return !document.shows[index].isFollowed
        }
    }

    /// Those of the feed's `episodes` that another device queued and this one doesn't have.
    public func missingQueuedEpisodes(in episodes: [Episode], of feedURL: URL, guids: [UUID: String]) async throws -> [Episode] {
        try await pool.read { db in
            guard let document = try LibrarySync.saved(db)?.document,
                  let index = document.showIndexes[FeedURLNormalizer.key(for: feedURL)] else { return [] }
            let show = document.shows[index].id
            let queued = Set(document.queuedEpisodes)
            return episodes.filter { episode in
                SyncDocument.episodeKeys(guid: guids[episode.id], audioURL: episode.audioURL?.absoluteString,
                                         title: episode.title, date: episode.publishedDate)
                    .contains { queued.contains(.init(show: show, key: $0)) }
            }
        }
    }

    /// Emits when something to sync changes, except the place in an episode, which changes all the time.
    public func observeSyncedLibrary() -> AsyncValueObservation<[String]> {
        ValueObservation
            .tracking { db in
                try String.fetchAll(db, sql: "SELECT episodeID FROM queue ORDER BY position")
                    + String.fetchAll(db, sql: """
                        SELECT feedURL FROM podcasts
                        WHERE NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id) ORDER BY id
                        """)
                    + String.fetchAll(db, sql: "SELECT CAST(COUNT(*) AS TEXT) FROM progress WHERE isFinished")
            }
            .removeDuplicates()
            .values(in: pool)
    }
}

/// One sync, inside one database write.
private nonisolated struct LibrarySync {
    typealias EpisodeID = SyncDocument.EpisodeID
    typealias Position = SyncDocument.Position

    /// The library as the last sync left it.
    struct Seen: Codable {
        struct QueuedEpisode: Codable {
            var id: UUID
            var feedKey: String
            var keys: [String]
        }

        /// Followed shows and one address key of each.
        var follows: [UUID: String] = [:]
        var queue: [QueuedEpisode] = []
        /// The entries that belonged to no episode here, to tell when there are others to look for.
        var missing = ""
    }

    struct Show {
        let id: UUID
        let url: URL
        var keys: [String]
        let isFollowed: Bool
    }

    struct Episode {
        let id: UUID
        let feedKey: String
        let keys: [String]
        /// Those of `keys` it had at another address, maybe as a copy that is gone. What the document says under
        /// these can add to what the listener did here, but not undo it.
        let formerKeys: Set<String>
    }

    let db: Database
    let now: Int64
    let device: String
    let isFirstSync: Bool
    var document: SyncDocument
    var seen: Seen
    /// Shows with a web address. Imported audio stays on its device.
    let shows: [Show]
    private var showIndexes: [String: Int]
    /// The queue as stored. An episode that can't be synced has no `Episode`.
    private var queue: [(id: UUID, episode: Episode?)]
    private var positions: [(episode: Episode, progress: Progress)] = []
    /// The episodes here by what the document can call them: those queued or started, and those looked up.
    private var located: [EpisodeID: Episode] = [:]

    // MARK: - Reading

    static func saved(_ db: Database) throws -> (device: String, document: SyncDocument, seen: Seen)? {
        guard let row = try Row.fetchOne(db, sql: "SELECT device, document, seen FROM sync_state") else { return nil }
        return (row["device"], try SyncDocument(data: row["document"]), try JSONDecoder().decode(Seen.self, from: row["seen"]))
    }

    init(db: Database, now: Date) throws {
        self.db = db
        self.now = Self.milliseconds(now)
        let saved = try Self.saved(db)
        isFirstSync = saved == nil
        device = saved?.device ?? String(UUID().uuidString.prefix(8))
        document = saved?.document ?? SyncDocument()
        document.devices.insert(device)
        seen = saved?.seen ?? Seen()

        var shows: [Show] = []
        for row in try Row.fetchAll(db, sql: """
            SELECT id, feedURL, NOT EXISTS (SELECT 1 FROM queue_only_sources WHERE podcastID = podcasts.id) AS isFollowed
            FROM podcasts ORDER BY id
            """) {
            guard let url = URL(string: row["feedURL"]), ["http", "https"].contains(url.scheme?.lowercased()) else { continue }
            shows.append(Show(id: try StoredUUID.decode(row["id"], column: "podcasts.id"), url: url,
                              keys: [FeedURLNormalizer.key(for: url)], isFollowed: row["isFollowed"]))
        }
        let current = Set(shows.flatMap(\.keys))
        var former: [UUID: [String]] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT podcastID, feedKey FROM former_feed_addresses") {
            guard !current.contains(row["feedKey"]) else { continue }
            former[try StoredUUID.decode(row["podcastID"], column: "podcastID"), default: []].append(row["feedKey"])
        }
        for index in shows.indices { shows[index].keys += former[shows[index].id] ?? [] }
        self.shows = shows
        showIndexes = [:]

        let queued = Dictionary(uniqueKeysWithValues: try Self.episodes(db, where: "e.id IN (SELECT episodeID FROM queue)")
            .map { ($0.id, $0) })
        queue = try Row.fetchAll(db, sql: "SELECT episodeID FROM queue ORDER BY position").map { row in
            let id = try StoredUUID.decode(row["episodeID"], column: "queue.episodeID")
            return (id, queued[id])
        }
    }

    static func episodes(
        _ db: Database, where condition: String, arguments: StatementArguments = StatementArguments()
    ) throws -> [Episode] {
        var former: [String: [String]] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT f.episodeID, f.audioURL FROM episode_former_addresses f JOIN episodes e ON e.id = f.episodeID
            JOIN podcasts ON podcasts.id = e.podcastID WHERE (\(condition))
            AND NOT EXISTS (SELECT 1 FROM episodes o WHERE o.podcastID = e.podcastID AND o.audioURL = f.audioURL)
            """, arguments: arguments) {
            former[row["episodeID"], default: []].append(row["audioURL"])
        }
        // A publisher ID given to different episodes identifies none of them.
        return try Row.fetchAll(db, sql: """
            SELECT e.id, e.title, e.audioURL, e.publishedDate, podcasts.feedURL,
                CASE WHEN EXISTS (SELECT 1 FROM episodes o WHERE o.podcastID = e.podcastID AND o.feedGUID = e.feedGUID
                                  AND o.title <> e.title) THEN NULL ELSE e.feedGUID END AS guid
            FROM episodes e JOIN podcasts ON podcasts.id = e.podcastID WHERE \(condition) ORDER BY e.fetchedAt, e.id
            """, arguments: arguments).compactMap { try Self.episode($0, formerAddresses: former[$0["id"]] ?? []) }
    }

    private static func episode(_ row: Row, formerAddresses: [String]) throws -> Episode? {
        guard let url = URL(string: row["feedURL"]), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        let formerKeys = formerAddresses.map(SyncDocument.addressKey)
        return Episode(
            id: try StoredUUID.decode(row["id"], column: "episodes.id"), feedKey: FeedURLNormalizer.key(for: url),
            keys: SyncDocument.episodeKeys(guid: row["guid"], audioURL: row["audioURL"], title: row["title"], date: row["publishedDate"])
                + formerKeys,
            formerKeys: Set(formerKeys)
        )
    }

    /// Everything `episode` can be called in the document, best first.
    private func ids(_ feedKey: String, _ keys: [String]) -> [EpisodeID] {
        guard let index = showIndexes[feedKey] else { return [] }
        let show = document.shows[index].id
        return keys.map { EpisodeID(show: show, key: $0) }
    }

    /// The names the document uses for it already, else the best one.
    private func names<Value>(_ feedKey: String, _ keys: [String], in items: [EpisodeID: Value]) -> [EpisodeID] {
        let ids = ids(feedKey, keys)
        let known = ids.filter { items[$0] != nil }
        return known.isEmpty ? Array(ids.prefix(1)) : known
    }

    private func queueItem(_ names: [EpisodeID]) -> SyncDocument.QueueItem? {
        names.compactMap { document.queue[$0] }.reduce(nil) { result, item in result.map { SyncDocument.latest($0, item) } ?? item }
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64(max(0, min(date.timeIntervalSince1970, 4e9)) * 1000)
    }

    /// Later than what it replaces, even if the other device's clock is ahead.
    private func time(after other: Int64?) -> Int64 { max(now, (other ?? 0) + 1) }

    // MARK: - Changes made here

    mutating func findLocalChanges(except heldID: UUID?) throws {
        findChangedShows()
        try findChangedQueue()
        try findChangedPositions(except: heldID)
    }

    private mutating func findChangedShows() {
        for (id, key) in seen.follows where !shows.contains(where: { $0.id == id && $0.isFollowed }) {
            guard let index = document.showIndexes[key], document.shows[index].isFollowed else { continue }
            // Followed twice here, at an old and a new address, and one of them is still followed.
            let keys = document.shows[index].keys
            if shows.contains(where: { $0.isFollowed && !Set($0.keys).isDisjoint(with: keys) }) { continue }
            document.shows[index].isFollowed = false
            document.shows[index].changedAt = time(after: document.shows[index].changedAt)
        }
        showIndexes = document.showIndexes
        for show in shows {
            guard let index = show.keys.compactMap({ showIndexes[$0] }).first else {
                // Nothing tells when it was followed before the first sync.
                document.shows.append(.init(url: show.url.absoluteString, keys: show.keys.sorted(), isFollowed: show.isFollowed,
                                            changedAt: isFirstSync || !show.isFollowed ? 0 : now))
                for key in show.keys { showIndexes[key] = document.shows.count - 1 }
                continue
            }
            let stored = document.shows[index]
            if show.isFollowed, !stored.isFollowed, seen.follows[show.id] == nil {
                document.shows[index].isFollowed = true
                document.shows[index].changedAt = time(after: stored.changedAt)
            }
            if !show.keys.allSatisfy(stored.keys.contains) {
                document.add(.init(url: show.url.absoluteString, keys: Set(stored.keys + show.keys).sorted(),
                                   isFollowed: document.shows[index].isFollowed, changedAt: document.shows[index].changedAt))
                showIndexes = document.showIndexes
            }
        }
        document.useCurrentShowIDs()
    }

    private mutating func findChangedQueue() throws {
        let here = Set(queue.map(\.id))
        for episode in seen.queue where !here.contains(episode.id) {
            let names = names(episode.feedKey, episode.keys, in: document.queue)
            guard let item = queueItem(names), item.isQueued else { continue }
            for name in names { document.queue[name] = .init(isQueued: false, changedAt: time(after: item.changedAt)) }
        }

        let seenOrder = seen.queue.map(\.id)
        let wasSeen = Set(seenOrder)
        let synced = queue.compactMap(\.episode)
        // A refresh queued these, not the listener, so anything another device did with them or the order wins.
        var automatic: [UUID: Date] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT episodeID, publishedDate FROM sync_auto_queued JOIN episodes ON episodes.id = episodeID
            """) {
            automatic[try StoredUUID.decode(row["episodeID"], column: "episodeID")] = row["publishedDate"] ?? .distantPast
        }
        try db.execute(sql: "DELETE FROM sync_auto_queued")
        var isReordered = synced.map(\.id).filter(wasSeen.contains) != seenOrder.filter(here.contains)
        for episode in synced where !wasSeen.contains(episode.id) {
            let names = names(episode.feedKey, episode.keys, in: document.queue)
            let item = queueItem(names)
            // Otherwise it was queued on another device, and has only now been added here for it.
            guard item?.isQueued != true else { continue }
            if !isFirstSync, let date = automatic[episode.id] {
                // Before every real change, and in the order they came out.
                if item == nil, let name = names.first {
                    document.queue[name] = .init(isQueued: true, changedAt: Self.milliseconds(date) / 1_000_000)
                }
                continue
            }
            isReordered = true
            for name in names { document.queue[name] = .init(isQueued: true, changedAt: isFirstSync ? 0 : time(after: item?.changedAt)) }
        }
        guard isReordered else { return }
        let order = synced.compactMap { names($0.feedKey, $0.keys, in: document.queue).first }
        document.queueOrder = Self.weave(document.queuedEpisodes, into: order)
        document.queueOrderChangedAt = isFirstSync ? 0 : time(after: document.queueOrderChangedAt)
    }

    /// `order` with each of `others` it lacks after the one it followed.
    private static func weave<ID: Hashable>(_ others: [ID], into order: [ID]) -> [ID] {
        let known = Set(order)
        var followers: [ID?: [ID]] = [:]
        var previous: ID?
        for id in others {
            if known.contains(id) { previous = id } else { followers[previous, default: []].append(id) }
        }
        return (followers[nil] ?? []) + order.flatMap { [$0] + (followers[$0] ?? []) }
    }

    private mutating func findChangedPositions(except heldID: UUID?) throws {
        var synced: [UUID: Position] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM sync_positions") {
            synced[try StoredUUID.decode(row["episodeID"], column: "sync_positions.episodeID")] =
                Position(seconds: row["seconds"], isFinished: row["isFinished"], changedAt: row["changedAt"])
        }
        var started = Dictionary(uniqueKeysWithValues: try Progress.fetchAll(db).map { ($0.episodeID, $0) })
        started = started.filter { $0.value.position >= 1 || $0.value.isFinished || synced[$0.key] != nil }
        for episode in try Self.episodes(db, where: "e.id IN (SELECT episodeID FROM progress)") {
            guard let progress = started[episode.id] else { continue }
            positions.append((episode, progress))
            if episode.id == heldID { continue }
            var place = Position(progress)
            let last = synced[episode.id]
            // Saved again, but in the same place: only opened, not listened to.
            if let last, last.isSamePlace(as: place) { continue }
            place.changedAt = max(min(Self.milliseconds(progress.updatedAt), now), (last?.changedAt ?? -1) + 1)
            try save(place, for: episode.id)
            let unplayed = Set(ids(episode.feedKey, episode.keys).filter {
                episode.formerKeys.contains($0.key) && document.positions[$0]?.isWorthAdding == false
            }.map(\.key))
            var names = names(episode.feedKey, episode.keys.filter { !unplayed.contains($0) }, in: document.positions)
            // Under a former address alone, a later "unplayed" would be ignored everywhere.
            if names.allSatisfy({ episode.formerKeys.contains($0.key) }) { names += ids(episode.feedKey, episode.keys).prefix(1) }
            for name in names {
                document.positions[name] = document.positions[name].map { SyncDocument.latest($0, place) } ?? place
            }
        }
    }

    private func save(_ place: Position, for episodeID: UUID) throws {
        try db.cachedStatement(sql: """
            INSERT OR REPLACE INTO sync_positions (episodeID, seconds, isFinished, changedAt) VALUES (?, ?, ?, ?)
            """).execute(arguments: [episodeID.uuidString, place.seconds, place.isFinished, place.changedAt])
    }

    // MARK: - Changes made elsewhere

    mutating func merge(_ remote: SyncDocument?) throws {
        guard let remote else { return }
        document = .merge(document, remote, isFirstMeeting: !remote.devices.isEmpty
            && remote.devices.isDisjoint(with: document.devices))
        showIndexes = document.showIndexes
    }

    /// Finds the episodes of entries that are neither queued nor started here. Reading every episode of a show is
    /// slow, so it's done only when there may be something new to find.
    mutating func locateMissingEpisodes(always: Bool) throws {
        for episode in positions.map(\.episode) + queue.compactMap(\.episode) {
            for id in ids(episode.feedKey, episode.keys) where located[id] == nil { located[id] = episode }
        }
        let missing = Set(document.queuedEpisodes).union(document.positions.filter { $0.value.isWorthAdding }.keys).subtracting(located.keys)
        let digest = SyncDocument.hash(missing.sorted().map(\.text).joined())
        guard !missing.isEmpty, always || digest != seen.missing else {
            seen.missing = digest
            return
        }
        seen.missing = digest
        let missingShows = Set(missing.map(\.show))
        for show in shows {
            guard let index = showIndexes[show.keys[0]], missingShows.contains(document.shows[index].id) else { continue }
            for episode in try Self.episodes(db, where: "e.podcastID = ?", arguments: [show.id.uuidString]) {
                for id in ids(episode.feedKey, episode.keys) where missing.contains(id) && located[id] == nil { located[id] = episode }
            }
        }
    }

    /// - Returns: The progress that changed here.
    mutating func applyPositions(playingID: UUID?) throws -> [Progress] {
        var changed: [Progress] = []
        func apply(_ place: Position, to episodeID: UUID, replacing old: Progress?) throws {
            let progress = Progress(episodeID: episodeID, position: place.seconds, duration: old?.duration, isFinished: place.isFinished,
                                    updatedAt: Date(timeIntervalSince1970: Double(place.changedAt) / 1000))
            try progress.save(db)
            try save(place, for: episodeID)
            changed.append(progress)
        }
        for (episode, progress) in positions where episode.id != playingID {
            let places = ids(episode.feedKey, episode.keys).compactMap { id in
                document.positions[id].flatMap { $0.isWorthAdding || !episode.formerKeys.contains(id.key) ? $0 : nil }
            }
            guard let first = places.first else { continue }
            let place = places.dropFirst().reduce(first) { SyncDocument.latest($0, $1) }
            if !place.isSamePlace(as: Position(progress)) { try apply(place, to: episode.id, replacing: progress) }
        }
        var added = Set(positions.map(\.episode.id))
        for (id, episode) in located.sorted(by: { $0.key < $1.key }) {
            guard let place = document.positions[id], place.isWorthAdding, episode.id != playingID,
                  added.insert(episode.id).inserted else { continue }
            try apply(place, to: episode.id, replacing: try Progress.fetchOne(db, key: episode.id.uuidString))
        }
        return changed
    }

    /// - Returns: Whether the queue changed here.
    mutating func applyQueue(playingID: UUID?) throws -> Bool {
        var kept = Set<UUID>()
        for (id, episode) in queue {
            var names = episode.map { ids($0.feedKey, $0.keys) } ?? []
            if let episode, names.contains(where: { !episode.formerKeys.contains($0.key) && document.queue[$0] != nil }) {
                names.removeAll { episode.formerKeys.contains($0.key) && document.queue[$0]?.isQueued == false }
            }
            // Imported audio is in no document. The playing episode stays until it ends or another is played.
            if queueItem(names)?.isQueued ?? true || id == playingID { kept.insert(id) }
        }
        var added = Set<UUID>()
        let wanted = document.queuedEpisodes.compactMap { located[$0]?.id }.filter { added.insert($0).inserted }
        let old = queue.map(\.id)
        let new = Self.weave(old.filter { kept.contains($0) || added.contains($0) }, into: wanted)

        let here = Dictionary(located.values.map { ($0.id, $0) }) { first, _ in first }
        seen.queue = new.compactMap { here[$0] }.map { .init(id: $0.id, feedKey: $0.feedKey, keys: $0.keys) }
        guard new != old else { return false }
        try db.execute(sql: "DELETE FROM queue")
        for (index, id) in new.enumerated() {
            try db.execute(sql: "INSERT INTO queue (episodeID, position) VALUES (?, ?)", arguments: [id.uuidString, index + 1])
        }
        return true
    }

    mutating func compareShows(_ result: inout SyncResult) {
        seen.follows = Dictionary(uniqueKeysWithValues: shows.filter(\.isFollowed).map { ($0.id, $0.keys[0]) })
        var followedHere = Set<String>()
        for show in shows where show.isFollowed {
            guard let index = showIndexes[show.keys[0]] else { continue }
            followedHere.insert(document.shows[index].id)
            if !document.shows[index].isFollowed { result.showsToUnfollow.append(show.id) }
        }
        let showsWithMissing = Set(document.queuedEpisodes.filter { located[$0] == nil }.map(\.show))
        for show in document.shows {
            guard let url = URL(string: show.url), ["http", "https"].contains(url.scheme?.lowercased()) else { continue }
            if show.isFollowed {
                if !followedHere.contains(show.id) { result.showsToFollow.append(url) }
            } else if showsWithMissing.contains(show.id) {
                result.feedsWithQueuedEpisodes.append(url)
            }
        }
    }

    func save(_ data: Data) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO sync_state (id, device, document, seen) VALUES (1, ?, ?, ?)",
                       arguments: [device, data, JSONEncoder().encode(seen)])
    }
}

private nonisolated extension SyncDocument.Position {
    init(_ progress: Progress) {
        self.init(seconds: Self.valid(progress.position), isFinished: progress.isFinished, changedAt: 0)
    }

    /// Nothing to tell an episode that hasn't been started.
    var isWorthAdding: Bool { isFinished || seconds >= 1 }
}
