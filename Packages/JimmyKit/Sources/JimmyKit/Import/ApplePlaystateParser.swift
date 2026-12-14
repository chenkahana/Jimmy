import Foundation

/// Parses `Podcasts Playstate.csv` from Apple's Data & Privacy export (privacy.apple.com →
/// Apple Media Services information → `Stores Activity/Apple TV and Podcast Information/`).
///
/// One row per episode Apple Podcasts knows about, synced across the listener's devices:
/// `Feed URL`, `Episode ID` (the item's RSS `<guid>`), `Last played on`, `Playback position`
/// (seconds), `Play count`, `Has been played?` and a few flags this parser does not need.
/// Times look like `2017-06-07T01:06:29.252Z`, flags are `Yes`, `No` or blank.
///
/// There are no titles or publish dates, so an entry is matched by feed URL and GUID only.
/// Most rows of a followed show are episodes never touched; those carry no history and are left out.
public nonisolated enum ApplePlaystateParser {
    /// Header names in the order Apple's file guide lists them, folded by `column(_:)`.
    enum Column: String {
        case feedURL = "feedurl"
        case episodeID = "episodeid"
        case lastPlayed = "lastplayedon"
        case markedPlayed = "markedasplayedon"
        case position = "playbackposition"
        case playCount = "playcount"
        case hasBeenPlayed = "hasbeenplayed"
    }

    /// The longest position taken as real: a week, far past any episode.
    static let maximumPosition: TimeInterval = 7 * 86_400

    /// The header row names both a feed URL and an episode id.
    public static func recognizes(_ data: Data) -> Bool {
        guard let header = CSV.rows(String(decoding: data.prefix(1024), as: UTF8.self)).first else { return false }
        let columns = Set(header.map(column))
        return columns.contains(Column.feedURL.rawValue) && columns.contains(Column.episodeID.rawValue)
    }

    /// - Throws: `ImportError.malformed` if the file has no Feed URL and Episode ID header.
    public static func parse(data: Data) throws -> ImportResult {
        let rows = CSV.rows(String(decoding: data, as: UTF8.self))
        guard let header = rows.first else { throw ImportError.malformed }
        var index: [String: Int] = [:]
        for (offset, name) in header.enumerated() where index[column(name)] == nil {
            index[column(name)] = offset
        }
        guard index[Column.feedURL.rawValue] != nil, index[Column.episodeID.rawValue] != nil else {
            throw ImportError.malformed
        }

        var history: [ImportedEpisodeState] = []
        var skipped: [Skipped] = []
        for row in rows.dropFirst() {
            func value(_ column: Column) -> String {
                guard let offset = index[column.rawValue], offset < row.count else { return "" }
                return row[offset].trimmingCharacters(in: .whitespaces)
            }
            let feed = value(.feedURL)
            let guid = value(.episodeID)
            if feed.isEmpty && guid.isEmpty { continue }

            // `1e309` reads as infinity and `1e100` as no real position; anything outside a week
            // counts as none.
            let position = Double(value(.position)).flatMap { (0...maximumPosition).contains($0) ? $0 : nil } ?? 0
            let playCount = Double(value(.playCount)) ?? 0
            let played = value(.hasBeenPlayed).lowercased() == "yes" || playCount > 0
            // Apple resets the position to 0 once an episode is finished, so a position means
            // still in progress, and a play with none means played through.
            guard position > 0 || played else { continue }

            guard let url = URL(string: feed), url.scheme != nil, url.host != nil, !guid.isEmpty else {
                skipped.append(Skipped(reason: "unreadable row: \(feed) \(guid)"))
                continue
            }
            let touched = [date(value(.lastPlayed)), date(value(.markedPlayed))].compactMap(\.self).max()
            history.append(ImportedEpisodeState(
                feedURL: url,
                title: "",
                guid: guid,
                position: position > 0 ? position : nil,
                isPlayed: position == 0,
                updatedAt: touched
            ))
        }
        return ImportResult(feeds: [], skipped: skipped, history: history)
    }

    /// `Has been played?` → `hasbeenplayed`: lowercased, letters and digits only.
    static func column(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func date(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        return fractional.date(from: text) ?? plain.date(from: text)
    }
}

/// Comma-separated values as Apple writes them: an optional byte order mark, quoted fields that
/// may hold commas, doubled quotes or line breaks, and `\n` or `\r\n` line ends.
nonisolated enum CSV {
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var scalars = text.unicodeScalars.makeIterator()
        var pending = scalars.next()
        if pending == "\u{FEFF}" { pending = scalars.next() }

        func endRow() {
            row.append(field)
            field = ""
            if row.count > 1 || !(row.first ?? "").isEmpty { rows.append(row) }
            row = []
        }

        while let scalar = pending {
            pending = scalars.next()
            if quoted {
                if scalar == "\"" {
                    if pending == "\"" {
                        field.unicodeScalars.append("\"")
                        pending = scalars.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"": quoted = true
            case ",":
                row.append(field)
                field = ""
            case "\r":
                if pending == "\n" { pending = scalars.next() }
                endRow()
            case "\n": endRow()
            default: field.unicodeScalars.append(scalar)
            }
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}
