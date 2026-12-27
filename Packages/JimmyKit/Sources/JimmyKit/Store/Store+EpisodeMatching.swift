import Foundation
import GRDB

/// Decides which stored episode of a show an item from its feed, a preview or a backup is. A wrong match
/// gives one episode another one's progress, played mark, download and Queue place, and a missed match
/// adds the episode twice.
///
/// The first line that fits a stored row decides:
///
/// | Stored row of the same show                                   | The item is                        |
/// |---------------------------------------------------------------|------------------------------------|
/// | Same GUID, other audio and date, and other title or 12 h later | not this row: the GUID is reused  |
/// | Same GUID, other audio and title, and a date is missing       | not this row: the GUID is reused   |
/// | Same GUID                                                     | this episode                       |
/// | - several such rows                                           | same audio, listened to, or oldest |
/// | Same audio, and the row or the item has no GUID               | this episode                       |
/// | Same audio, other GUID, which is now at another address       | a new episode                      |
/// | Same audio, other GUID, gone from the feed; same title or date | this episode, with a new GUID     |
/// | Same audio, any other GUID (a fixed "latest.mp3")             | left out                           |
/// | Same title and date as no other row or item, and no item has the row's audio address or own GUID | this episode |
/// | None of these                                                 | a new episode                      |
///
/// A GUID that several items share identifies none of them. In the title and date line, a row whose GUID is
/// not in the feed counts only while the show moves to a new address, where a host may give out new GUIDs.
nonisolated extension Store {
    struct ListedEpisode {
        let episode: Episode
        let guid: String?
    }

    /// The items being matched together.
    struct EpisodeList {
        let items: [ListedEpisode]
        private let guidCounts: [String: Int]
        private let enclosureByGUID: [String: URL?]
        fileprivate let enclosures: Set<String>
        fileprivate let titleCounts: [TitleAndDate: Int]

        init(_ items: [ListedEpisode]) {
            self.items = items
            guidCounts = Dictionary(items.compactMap(\.guid).map { ($0, 1) }, uniquingKeysWith: +)
            enclosureByGUID = Dictionary(items.compactMap { item in item.guid.map { ($0, item.episode.audioURL) } },
                                         uniquingKeysWith: { first, _ in first })
            enclosures = Set(items.compactMap { $0.episode.audioURL?.absoluteString })
            titleCounts = Dictionary(items.compactMap { TitleAndDate($0.episode) }.map { ($0, 1) }, uniquingKeysWith: +)
        }

        init(_ parsed: ParsedFeed) {
            let aligned = parsed.publisherItemGUIDs.count == parsed.episodes.count
            self.init(parsed.episodes.enumerated().map { index, episode in
                let guid = aligned ? parsed.publisherItemGUIDs[index]
                    : parsed.guids[episode.id] ?? parsed.links[episode.id]?.guid
                return ListedEpisode(episode: episode, guid: guid?.isEmpty == false ? guid : nil)
            })
        }

        func contains(_ guid: String) -> Bool { guidCounts[guid] != nil }
        func identifiesOneItem(_ guid: String) -> Bool { guidCounts[guid] == 1 }
        fileprivate func isElsewhere(_ guid: String, than url: URL?) -> Bool {
            identifiesOneItem(guid) && enclosureByGUID[guid] != .some(url)
        }
    }

    struct TitleAndDate: Hashable {
        let title: String
        let second: Int

        init?(_ episode: Episode) { self.init(episode.title, episode.publishedDate) }

        init?(_ title: String, _ date: Date?) {
            guard let date else { return nil }
            self.title = title
            second = Self.second(date)
        }

        static func second(_ date: Date) -> Int { Int(date.timeIntervalSince1970.rounded()) }
    }

    enum EpisodeMatch {
        case same(UUID, replacesGUID: Bool)
        /// Another episode, but the stored one has its audio address.
        case otherAtSameAddress(UUID)
        case none
    }

    /// Every line of the table but the title and date one, which is `episodesMissing(from:)`.
    static func storedEpisode(
        for item: ListedEpisode, in list: EpisodeList, podcast: Podcast, db: Database
    ) throws -> EpisodeMatch {
        if let guid = item.guid, list.identifiesOneItem(guid),
           let id = try storedEpisodeID(guid: guid, like: item.episode, podcastID: podcast.id, db: db) {
            return .same(id, replacesGUID: false)
        }

        guard let row = try storedRow(atAddressOrIDOf: item.episode, in: list, podcast: podcast, db: db) else { return .none }
        let id = try StoredUUID.decode(row["id"], column: "episodes.id")
        guard let guid = item.guid, let storedGUID: String = row["feedGUID"], storedGUID != guid else {
            return .same(id, replacesGUID: false)
        }
        if list.contains(storedGUID) {
            return list.isElsewhere(storedGUID, than: item.episode.audioURL) ? .none : .otherAtSameAddress(id)
        }
        let isSameEpisode = row["title"] == item.episode.title || isSameDate(row["publishedDate"], item.episode.publishedDate) == true
        return isSameEpisode ? .same(id, replacesGUID: true) : .otherAtSameAddress(id)
    }

    /// The row that `guid` identifies, unless the publisher has reused it for `episode`.
    static func storedEpisodeID(guid: String, like episode: Episode, podcastID: UUID, db: Database) throws -> UUID? {
        let ids = try Row.fetchAll(db.cachedStatement(sql: """
            SELECT id, title, audioURL, publishedDate FROM episodes WHERE podcastID = ? AND feedGUID = ?
            """), arguments: [podcastID.uuidString, guid])
            .filter { row in
                guard let audio: String = row["audioURL"], let newAudio = episode.audioURL?.absoluteString,
                      audio != newAudio else { return true }
                let hasOtherTitle = row["title"] != episode.title
                guard let date: Date = row["publishedDate"], let newDate = episode.publishedDate else { return !hasOtherTitle }
                // A show can give every episode the same title too, such as a daily bulletin.
                let isLater = newDate.timeIntervalSince(date) >= 12 * 3600
                return isSameDate(date, newDate) == true || !(hasOtherTitle || isLater)
            }
            .map { try StoredUUID.decode($0["id"], column: "episodes.id") }
        guard ids.count > 1 else { return ids.first }

        // 7.3.2 and earlier added an episode again whenever its audio address changed.
        let ranked = try String.fetchAll(db, sql: """
            SELECT id FROM episodes WHERE podcastID = ? AND feedGUID = ?
            ORDER BY audioURL IS ? DESC, starred
                OR EXISTS (SELECT 1 FROM queue WHERE episodeID = episodes.id)
                OR EXISTS (SELECT 1 FROM progress WHERE episodeID = episodes.id AND (position > 0 OR isFinished))
                OR EXISTS (SELECT 1 FROM downloads WHERE episodeID = episodes.id)
                OR EXISTS (SELECT 1 FROM bookmarks WHERE episodeID = episodes.id) DESC, fetchedAt, id
            """, arguments: [podcastID.uuidString, guid, episode.audioURL?.absoluteString])
        return ranked.lazy.compactMap { UUID(uuidString: $0) }.first { ids.contains($0) }
    }

    private static func storedRow(
        atAddressOrIDOf episode: Episode, in list: EpisodeList, podcast: Podcast, db: Database
    ) throws -> Row? {
        if let audioURL = episode.audioURL,
           let row = try Row.fetchOne(db.cachedStatement(sql: """
               SELECT id, title, publishedDate, feedGUID FROM episodes WHERE podcastID = ? AND audioURL = ?
               ORDER BY id = ? DESC, id LIMIT 1
               """), arguments: [podcast.id.uuidString, audioURL.absoluteString, episode.id.uuidString]) {
            return row
        }
        // IDs are made from the first audio address, or from title and date for an item without audio.
        let scopedID = FeedIDs.generateFeedScopedEpisodeID(
            feedURL: podcast.feedURL, audioURL: episode.audioURL, fallbackID: episode.id
        )
        for id in [episode.id, scopedID] {
            guard let row = try Row.fetchOne(db.cachedStatement(sql: """
                SELECT id, title, publishedDate, feedGUID, audioURL FROM episodes WHERE id = ? AND podcastID = ?
                """), arguments: [id.uuidString, podcast.id.uuidString]) else { continue }
            guard episode.audioURL != nil, let address: String = row["audioURL"] else { return row }
            // This row has moved to another address since. It is the item only if nothing else can be.
            if row["feedGUID"] == nil, !list.enclosures.contains(address) { return row }
        }
        return nil
    }

    /// The title and date line of the table: the rows it can match, before anything is inserted.
    static func episodesMissing(
        from list: EpisodeList, podcastID: UUID, ignoresOtherGUIDs: Bool, db: Database
    ) throws -> [TitleAndDate: UUID] {
        var rowsByKey: [TitleAndDate: [Row]] = [:]
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, title, publishedDate, audioURL, feedGUID FROM episodes
            WHERE podcastID = ? AND publishedDate IS NOT NULL
            """, arguments: [podcastID.uuidString])
        for row in rows {
            guard let key = TitleAndDate(row["title"], row["publishedDate"]), list.titleCounts[key] == 1 else { continue }
            rowsByKey[key, default: []].append(row)
        }
        return try rowsByKey.compactMapValues { rows in
            guard rows.count == 1, let row = rows.first else { return nil }
            if let enclosure: String = row["audioURL"], list.enclosures.contains(enclosure) { return nil }
            if let guid: String = row["feedGUID"] {
                guard list.contains(guid) ? !list.identifiesOneItem(guid) : ignoresOtherGUIDs else { return nil }
            }
            return try StoredUUID.decode(row["id"], column: "episodes.id")
        }
    }

    /// 7.3.2 and earlier added an episode again whenever its audio address changed. Deletes the copies that hold
    /// nothing of the listener's, so the rules above find the one that is left and bring it up to date.
    ///
    /// Copies have the title and date of one item in the feed, and no other GUID or item's audio address. One of
    /// them has that item's GUID or address, so the others are its past. If the listener used several, all stay.
    /// - Parameter openIDs: Episodes that a screen or the player has now. They count as used.
    /// - Returns: Whether that alone kept a copy, so the feed has to be read in full again.
    static func removeUnusedCopies(
        of list: EpisodeList, podcastID: UUID, openIDs: Set<UUID>, db: Database
    ) throws -> Bool {
        let repeatedDates = try Set(Date.fetchAll(db, sql: """
            SELECT publishedDate FROM episodes WHERE podcastID = ? AND publishedDate IS NOT NULL
            GROUP BY publishedDate HAVING COUNT(*) > 1
            """, arguments: [podcastID.uuidString]).map(TitleAndDate.second))
        guard !repeatedDates.isEmpty else { return false }

        var keptOpenCopy = false
        let openTexts = Set(openIDs.map(\.uuidString))
        var rowsByKey: [TitleAndDate: [Row]] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT id, title, publishedDate, audioURL, feedGUID, isNew IS 0 AS isSeen, starred
                OR EXISTS (SELECT 1 FROM queue WHERE episodeID = episodes.id)
                OR EXISTS (SELECT 1 FROM queue_retained_episodes WHERE episodeID = episodes.id)
                OR EXISTS (SELECT 1 FROM progress WHERE episodeID = episodes.id AND (position > 0 OR isFinished))
                OR EXISTS (SELECT 1 FROM downloads WHERE episodeID = episodes.id)
                OR EXISTS (SELECT 1 FROM bookmarks WHERE episodeID = episodes.id) AS isUsed
            FROM episodes WHERE podcastID = ? AND publishedDate IS NOT NULL ORDER BY fetchedAt, id
            """, arguments: [podcastID.uuidString]) {
            guard let key = TitleAndDate(row["title"], row["publishedDate"]), repeatedDates.contains(key.second) else { continue }
            rowsByKey[key, default: []].append(row)
        }
        for item in list.items {
            guard let key = TitleAndDate(item.episode), list.titleCounts[key] == 1,
                  let rows = rowsByKey[key], rows.count > 1 else { continue }
            let address = item.episode.audioURL?.absoluteString
            let areCopies = rows.allSatisfy { row in
                let guid: String? = row["feedGUID"], enclosure: String? = row["audioURL"]
                return (guid == nil || guid == item.guid)
                    && (enclosure == address || enclosure.map(list.enclosures.contains) != true)
            }
            let hasCurrent = rows.contains { row in
                (address != nil && row["audioURL"] == address) || (item.guid != nil && row["feedGUID"] == item.guid)
            }
            guard areCopies, hasCurrent else { continue }
            let used = rows.filter { row in row["isUsed"] || openTexts.contains(row["id"]) }
            if used.count > 1, rows.filter({ $0["isUsed"] }).count <= 1 { keptOpenCopy = true }
            guard used.count <= 1,
                  let kept = used.first ?? rows.first(where: { $0["audioURL"] == address }) ?? rows.first else { continue }
            let keptID: String = kept["id"]
            if rows.contains(where: { $0["isSeen"] }) {
                try db.execute(sql: "UPDATE episodes SET isNew = 0 WHERE id = ?", arguments: [keptID])
            }
            // The surviving row can also move to the current address. Another device may know
            // its previous address from before it received the publisher GUID.
            if let address {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO episode_former_addresses (episodeID, audioURL)
                    SELECT id, audioURL FROM episodes WHERE id = ? AND audioURL <> ?
                    """, arguments: [keptID, address])
            }
            for row in rows where row["id"] != keptID {
                // Another device may know the episode only by this address.
                try db.execute(sql: """
                    INSERT OR IGNORE INTO episode_former_addresses (episodeID, audioURL)
                    SELECT :kept, audioURL FROM episodes WHERE id = :copy AND audioURL IS NOT NULL
                    UNION SELECT :kept, audioURL FROM episode_former_addresses WHERE episodeID = :copy
                    """, arguments: ["kept": keptID, "copy": row["id"] as String])
                _ = try Episode.deleteOne(db, key: row["id"] as String)
            }
        }
        return keptOpenCopy
    }

    /// An ID for a new row. The parser makes it from the audio address alone, so it can belong to an episode
    /// of another show, or to one of this show that has moved to another address. Nil if every ID is taken.
    static func unusedEpisodeID(for item: ListedEpisode, feedURL: URL, db: Database) throws -> UUID? {
        let episode = item.episode
        let date = episode.publishedDate.map { String(TitleAndDate.second($0)) } ?? ""
        let detail = [item.guid ?? "", episode.audioURL?.absoluteString ?? "", episode.title, date].joined(separator: "\n")
        let candidates = [
            episode.id,
            FeedIDs.generateFeedScopedEpisodeID(feedURL: feedURL, audioURL: episode.audioURL, fallbackID: episode.id),
            FeedIDs.generateFeedScopedEpisodeID(feedURL: feedURL, detail: detail),
        ]
        return try candidates.first { id in
            try Bool.fetchOne(db.cachedStatement(sql: "SELECT EXISTS (SELECT 1 FROM episodes WHERE id = ?)"),
                              arguments: [id.uuidString]) == false
        }
    }

    /// Nil if either date is unknown.
    private static func isSameDate(_ first: Date?, _ second: Date?) -> Bool? {
        guard let first, let second else { return nil }
        return TitleAndDate.second(first) == TitleAndDate.second(second)
    }
}
