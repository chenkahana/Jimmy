import CryptoKit
import Foundation

/// The library as devices share it: followed shows, the Queue, and where you are in each episode.
///
/// Every device merges what it reads into its own copy and writes the result back, so one device's write
/// replacing another's loses nothing. Each value has the time it was changed, and the latest change wins.
/// Shows are known by feed address and episodes by a hash of their publisher ID, since IDs in the database can
/// differ between devices.
public nonisolated struct SyncDocument: Equatable, Sendable {
    struct Show: Codable, Equatable, Sendable {
        /// Where to follow it.
        var url: String
        /// `FeedURLNormalizer` keys of every address it is known by, sorted.
        var keys: [String]
        var isFollowed: Bool
        var changedAt: Int64

        var id: String { SyncDocument.hash(keys.first ?? "") }

        enum CodingKeys: String, CodingKey { case url = "u", keys = "k", isFollowed = "f", changedAt = "t" }
    }

    struct QueueItem: Equatable, Sendable {
        var isQueued: Bool
        var changedAt: Int64
    }

    struct Position: Equatable, Sendable {
        var seconds: Double
        var isFinished: Bool
        var changedAt: Int64

        /// Whole seconds that fit any episode, whatever was stored.
        static func valid(_ seconds: Double) -> Double {
            seconds.isFinite ? min(max(0, seconds), 1e9).rounded(.down) : 0
        }

        func isSamePlace(as other: Position) -> Bool {
            isFinished == other.isFinished && abs(seconds - other.seconds) < 1.5
        }

        func isFurther(than other: Position) -> Bool {
            isFinished != other.isFinished ? isFinished : seconds > other.seconds
        }
    }

    /// An episode: its show's `Show.id`, and one of `episodeKeys(guid:audioURL:title:date:)`.
    struct EpisodeID: Hashable, Comparable, Sendable {
        var show: String
        var key: String

        var text: String { show + "." + key }

        static func < (first: EpisodeID, second: EpisodeID) -> Bool {
            (first.show, first.key) < (second.show, second.key)
        }
    }

    /// The devices whose library is in here.
    var devices: Set<String> = []
    var shows: [Show] = []
    var queue: [EpisodeID: QueueItem] = [:]
    var queueOrder: [EpisodeID] = []
    var queueOrderChangedAt: Int64 = 0
    var positions: [EpisodeID: Position] = [:]

    // MARK: - Identity

    static func hash(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8)).prefix(9)).base64EncodedString()
    }

    /// What an episode can be called, best first. A device that hasn't read the feed lately may only know
    /// the audio address.
    static func episodeKeys(guid: String?, audioURL: String?, title: String, date: Date?) -> [String] {
        var keys: [String] = []
        if let guid, !guid.isEmpty { keys.append(hash("g:" + guid)) }
        if let audioURL { keys.append(addressKey(audioURL)) }
        if keys.isEmpty { keys.append(hash("t:\(title)\n\(date.map { Int64($0.timeIntervalSince1970.rounded()) } ?? 0)")) }
        return keys
    }

    static func addressKey(_ audioURL: String) -> String { hash("a:" + audioURL) }

    /// Places in `shows` by address key.
    var showIndexes: [String: Int] {
        Dictionary(shows.enumerated().flatMap { index, show in show.keys.map { ($0, index) } }) { first, _ in first }
    }

    /// The Queue in play order. An item the order doesn't know, because two devices changed the Queue at once, goes last.
    var queuedEpisodes: [EpisodeID] {
        let known = Set(queueOrder)
        let ordered = queueOrder.filter { queue[$0]?.isQueued == true }
        let others = queue.filter { $0.value.isQueued && !known.contains($0.key) }
            .sorted { ($0.value.changedAt, $0.key) < ($1.value.changedAt, $1.key) }.map(\.key)
        return ordered + others
    }

    // MARK: - Merging

    /// - Parameter isFirstMeeting: Neither side has seen the other's library. No time tells which device is right,
    ///   so a show followed on either stays followed, and each episode keeps the place furthest in.
    static func merge(_ first: SyncDocument, _ second: SyncDocument, isFirstMeeting: Bool) -> SyncDocument {
        var merged = first
        merged.devices.formUnion(second.devices)
        var indexes = merged.showIndexes
        for show in second.shows {
            if let index = show.keys.first.flatMap({ indexes[$0] }), merged.shows[index].keys == show.keys {
                merged.shows[index] = Self.joined(merged.shows[index], show, isFirstMeeting: isFirstMeeting)
            } else {
                merged.add(show, isFirstMeeting: isFirstMeeting)
                indexes = merged.showIndexes
            }
        }
        merged.useCurrentShowIDs()
        var second = second
        second.shows = merged.shows
        second.useCurrentShowIDs()

        merged.queue.merge(second.queue) { Self.latest($0, $1) }
        func rank(_ document: SyncDocument) -> (Int64, Int, String) {
            (document.queueOrderChangedAt, document.queueOrder.count, document.queueOrder.map(\.text).joined())
        }
        if rank(second) > rank(merged) {
            merged.queueOrder = second.queueOrder
            merged.queueOrderChangedAt = second.queueOrderChangedAt
        }
        merged.positions.merge(second.positions) { Self.latest($0, $1, isFirstMeeting: isFirstMeeting) }
        return merged
    }

    static func latest(_ first: QueueItem, _ second: QueueItem) -> QueueItem {
        if first.changedAt != second.changedAt { return first.changedAt > second.changedAt ? first : second }
        return first.isQueued ? first : second
    }

    static func latest(_ first: Position, _ second: Position, isFirstMeeting: Bool = false) -> Position {
        var winner = first.isFurther(than: second) ? first : second
        if !isFirstMeeting, first.changedAt != second.changedAt {
            winner = first.changedAt > second.changedAt ? first : second
        }
        winner.changedAt = max(first.changedAt, second.changedAt)
        return winner
    }

    /// Adds a show, joining it with every one that shares an address.
    mutating func add(_ show: Show, isFirstMeeting: Bool = false) {
        var new = show
        new.keys = Set(show.keys).sorted()
        while let index = shows.firstIndex(where: { !Set(new.keys).isDisjoint(with: $0.keys) }) {
            new = Self.joined(shows.remove(at: index), new, isFirstMeeting: isFirstMeeting)
        }
        shows.append(new)
    }

    private static func joined(_ first: Show, _ second: Show, isFirstMeeting: Bool) -> Show {
        // The one that knows more addresses knows of the latest move.
        let url = first.keys.count == second.keys.count
            ? max(first.url, second.url) : (first.keys.count > second.keys.count ? first.url : second.url)
        let isFollowed = isFirstMeeting || first.changedAt == second.changedAt
            ? first.isFollowed || second.isFollowed
            : (first.changedAt > second.changedAt ? first : second).isFollowed
        return Show(url: url, keys: first.keys == second.keys ? first.keys : Set(first.keys + second.keys).sorted(),
                    isFollowed: isFollowed, changedAt: max(first.changedAt, second.changedAt))
    }

    /// A show's ID changes when an address is added to it. Its episodes follow.
    mutating func useCurrentShowIDs() {
        var ids: [String: String] = [:]
        for show in shows {
            for key in show.keys { ids[Self.hash(key)] = show.id }
        }
        func current(_ id: EpisodeID) -> EpisodeID { EpisodeID(show: ids[id.show] ?? id.show, key: id.key) }
        guard queue.keys.contains(where: { current($0) != $0 }) || positions.keys.contains(where: { current($0) != $0 })
            || queueOrder.contains(where: { current($0) != $0 }) else { return }
        queue = Dictionary(queue.map { (current($0.key), $0.value) }) { Self.latest($0, $1) }
        positions = Dictionary(positions.map { (current($0.key), $0.value) }) { Self.latest($0, $1) }
        var seen = Set<EpisodeID>()
        queueOrder = queueOrder.map(current).filter { seen.insert($0).inserted }
    }

    // MARK: - Size

    /// iCloud keeps 1 MB for the app in all, so the oldest entries go first.
    static let maxPositions = 10_000
    static let maxRemovedQueueItems = 5_000
    static let maxRemovedShows = 500
    static let maxQueuedItems = 2_000

    /// Without what no device needs any more, in an order that doesn't depend on who wrote it.
    func trimmed(maxPositions: Int = Self.maxPositions) -> SyncDocument {
        var trimmed = self
        func newest<Key: Comparable, Value>(_ items: [Key: Value], _ count: Int, _ date: (Value) -> Int64) -> [Key: Value] {
            guard items.count > count else { return items }
            return Dictionary(uniqueKeysWithValues: items
                .sorted { (date($0.value), $0.key) > (date($1.value), $1.key) }.prefix(count).map { ($0.key, $0.value) })
        }
        trimmed.positions = newest(positions, maxPositions) { $0.changedAt }
        let queued = Set(queuedEpisodes.prefix(Self.maxQueuedItems))
        trimmed.queue = queue.filter { queued.contains($0.key) }
        trimmed.queue.merge(newest(queue.filter { !$0.value.isQueued }, Self.maxRemovedQueueItems) { $0.changedAt }) { $1 }
        trimmed.queueOrder = queueOrder.filter { queued.contains($0) }

        let used = Set(trimmed.queue.keys.map(\.show)).union(trimmed.positions.keys.map(\.show))
        let unfollowed = shows.filter { !$0.isFollowed && $0.changedAt > 0 }
        let removed = newest(Dictionary(unfollowed.map { ($0.id, $0) }) { $1 }, Self.maxRemovedShows) { $0.changedAt }
        trimmed.shows = shows.filter { $0.isFollowed || removed[$0.id] != nil || used.contains($0.id) }
            .sorted { $0.id < $1.id }
        return trimmed
    }
}
