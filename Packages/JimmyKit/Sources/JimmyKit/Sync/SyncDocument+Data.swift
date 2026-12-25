import Foundation

/// The bytes kept in iCloud: compressed JSON, with episodes grouped by show.
nonisolated extension SyncDocument {
    public enum DataError: Error, Sendable {
        /// A later Jimmy wrote it. Writing over it could lose what this one doesn't know about.
        case newerVersion
        case tooLarge
    }

    private static let version = 1
    /// iCloud keeps 1 MB for the app in all.
    static let maxBytes = 900_000

    private struct Version: Decodable {
        let v: Int
    }

    /// Stored values are arrays, such as `[seconds, isFinished, changedAt]`, since there can be thousands.
    private struct Stored: Codable {
        var v: Int
        var devices: [String]
        var shows: [Show]
        var queue: [String: [String: [Int64]]]
        var order: [String]
        var orderChangedAt: Int64
        var positions: [String: [String: [Int64]]]
    }

    public init(data: Data) throws {
        let json = try (data as NSData).decompressed(using: .zlib) as Data
        let decoder = JSONDecoder()
        guard try decoder.decode(Version.self, from: json).v <= Self.version else { throw DataError.newerVersion }
        let stored = try decoder.decode(Stored.self, from: json)
        devices = Set(stored.devices)
        for show in stored.shows where !show.keys.isEmpty { add(show) }
        for (show, items) in stored.queue {
            for (key, item) in items where item.count == 2 {
                queue[EpisodeID(show: show, key: key)] = QueueItem(isQueued: item[0] != 0, changedAt: Self.time(item[1]))
            }
        }
        for (show, items) in stored.positions {
            for (key, item) in items where item.count == 3 {
                positions[EpisodeID(show: show, key: key)] = Position(
                    seconds: Position.valid(Double(item[0])), isFinished: item[1] != 0, changedAt: Self.time(item[2])
                )
            }
        }
        queueOrder = stored.order.compactMap { text in
            let parts = text.split(separator: ".")
            return parts.count == 2 ? EpisodeID(show: String(parts[0]), key: String(parts[1])) : nil
        }
        queueOrderChangedAt = Self.time(stored.orderChangedAt)
        useCurrentShowIDs()
    }

    /// Far below overflow, since every local change is stamped later than what it replaces.
    private static func time(_ value: Int64) -> Int64 { min(max(0, value), 1 << 52) }

    /// The document as every device would write it, and its bytes.
    func written() throws -> (document: SyncDocument, data: Data) {
        var maxPositions = Self.maxPositions
        while true {
            let document = trimmed(maxPositions: maxPositions)
            let data = try document.data()
            if data.count <= Self.maxBytes { return (document, data) }
            guard maxPositions > 0 else { throw DataError.tooLarge }
            maxPositions = maxPositions > 100 ? maxPositions / 2 : 0
        }
    }

    private func data() throws -> Data {
        var stored = Stored(v: Self.version, devices: devices.sorted(), shows: shows, queue: [:],
                            order: queueOrder.map(\.text), orderChangedAt: queueOrderChangedAt, positions: [:])
        for (id, item) in queue { stored.queue[id.show, default: [:]][id.key] = [item.isQueued ? 1 : 0, item.changedAt] }
        for (id, place) in positions {
            stored.positions[id.show, default: [:]][id.key] = [
                Int64(place.seconds), place.isFinished ? 1 : 0, place.changedAt
            ]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try (encoder.encode(stored) as NSData).compressed(using: .zlib) as Data
    }
}
