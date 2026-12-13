import Foundation

/// Any file a podcast app exports, read without asking which app it came from: OPML (Overcast,
/// Pocket Casts, Castro and most others), Spotify's account data download, a Google Takeout
/// subscriptions file, an Apple bulk JSON, Podcast Export's listening history (Apple Podcasts,
/// with played state and progress), or plain text with feed and show links in it.
public nonisolated enum ImportFile {
    public enum Kind: Sendable, Equatable {
        case opml
        case spotifyDataExport
        case googleTakeout
        case appleBulkJSON
        case podcastExportHistory
        case links
    }

    public static func kind(of data: Data) -> Kind? {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        if head.contains("<opml") { return .opml }
        // Podcast Export's marker check is exact; Spotify's shape check ("shows"/"episodes"
        // arrays) would claim the history file, so the marker wins.
        if PodcastExportParser.recognizes(data) { return .podcastExportHistory }
        if SpotifyDataExportParser.recognizes(data) { return .spotifyDataExport }
        if let json = try? JSONSerialization.jsonObject(with: data) {
            if let object = json as? [String: Any], object["subscriptions"] != nil { return .googleTakeout }
            if let array = json as? [[String: Any]], array.first?["feedUrl"] != nil { return .appleBulkJSON }
            return nil
        }
        return LinkTextParser.parse(String(decoding: data, as: UTF8.self)).feeds.isEmpty ? nil : .links
    }

    /// - Throws: `ImportError.malformed` if the file isn't any of the kinds above.
    public static func parse(data: Data) throws -> ImportResult {
        switch kind(of: data) {
        case .opml: return try OPMLParser.parse(data: data)
        case .spotifyDataExport: return try SpotifyDataExportParser.parse(data: data)
        case .googleTakeout: return try GoogleTakeoutParser.parse(data: data)
        case .appleBulkJSON: return try AppleBulkImportParser.parse(data: data)
        case .podcastExportHistory: return try PodcastExportParser.parse(data: data)
        case .links: return LinkTextParser.parse(String(decoding: data, as: UTF8.self))
        case nil: throw ImportError.malformed
        }
    }
}

/// Every link in a block of text: RSS feeds, Apple Podcasts show pages and Spotify show pages,
/// one per line or mixed into prose (a note, a message). A line that is only an Apple Podcasts id
/// counts as that show's page, and a `<feed URL or id>\t<name>` line (older copies of the shortcut)
/// is that show with its name as the fallback search.
///
/// `oneShowPerLine` reads the shortcut's hand-off, where every line is one show as Shortcuts writes a
/// Podcast as text: `Name by Author (https://podcasts.apple.com/…/id…)`, or only the name for a show
/// with no Apple Podcasts page, which Jimmy then searches for by name. A file or paste of such a
/// list (see `showList`) is read the same way.
public nonisolated enum LinkTextParser {
    public static func parse(_ text: String, oneShowPerLine: Bool = false) -> ImportResult {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return ImportResult(feeds: [], skipped: [])
        }
        let lines = text.components(separatedBy: .newlines)
        var candidates: [ImportedFeed] = []
        var showNames: [ImportedShowName] = []
        func add(_ show: (ImportedFeed?, ImportedShowName?)) {
            if let feed = show.0 { candidates.append(feed) }
            if let name = show.1 { showNames.append(name) }
        }
        if oneShowPerLine {
            lines.map(withoutDirectionMarks).filter { !$0.isEmpty }.forEach { add(showLine($0, detector: detector)) }
        } else if let shows = showList(text) {
            shows.forEach { add(showLine($0, detector: detector)) }
        } else {
            lines.filter { $0.contains("\t") }.forEach { add(tabLine($0)) }
            let prose = lines.filter { !$0.contains("\t") }.joined(separator: "\n")
            let range = NSRange(prose.startIndex..., in: prose)
            candidates += detector.matches(in: prose, range: range).compactMap { match -> ImportedFeed? in
                match.url.flatMap(feedLink).map { ImportedFeed(feedURL: $0, title: nil) }
            }
            candidates += prose.components(separatedBy: CharacterSet(charactersIn: "\n,;")).compactMap { appleFeed(id: $0, title: nil) }
        }
        let (feeds, skipped) = FeedDeduplicator.deduplicate(candidates)
        return ImportResult(feeds: feeds, skipped: skipped, showNames: showNames)
    }

    /// The shows in a list of Podcasts that Shortcuts combined into text, as a "Get Podcasts from
    /// Library" shortcut saves it: `Name by Author (https://podcasts.apple.com/…)` items, or bare
    /// names, joined by new lines or a custom separator such as `--//--`. The separator is what
    /// follows every Apple link in common, up to the first letter or digit. Nil unless at least
    /// half the items have that shape, so a note with a few links in it stays prose.
    static func showList(_ text: String) -> [String]? {
        let plain = withoutDirectionMarks(text)
        let following = plain.matches(of: #/\(https://podcasts\.apple\.com/[^\s)]+\)/#)
            .map { plain[$0.range.upperBound...] }
            .filter { !$0.isEmpty }
        guard var separator = following.first.map(String.init) else { return nil }
        for rest in following.dropFirst() { separator = String(separator.commonPrefix(with: rest)) }
        separator = String(separator.prefix { !$0.isLetter && !$0.isNumber })
        guard !separator.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let items = plain.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let shaped = items.filter { $0.wholeMatch(of: #/.+ by .+\(https://podcasts\.apple\.com/[^\s)]+\)/#) != nil }
        return shaped.count >= 2 && shaped.count * 2 >= items.count ? items : nil
    }

    /// One show from the shortcut: a tab line, a link with the show's name in front of it, an id,
    /// or a bare name.
    private static func showLine(_ line: String, detector: NSDataDetector) -> (ImportedFeed?, ImportedShowName?) {
        if line.contains("\t") { return tabLine(line) }
        if let match = detector.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let url = match.url.flatMap(feedLink), let range = Range(match.range, in: line) {
            return (ImportedFeed(feedURL: url, title: showTitle(before: line[..<range.lowerBound])), nil)
        }
        if let feed = appleFeed(id: line, title: nil) { return (feed, nil) }
        return (nil, ImportedShowName(title: line, publisher: nil))
    }

    /// `<feed URL or id>\t<name>`; a blank first column leaves only the name.
    private static func tabLine(_ line: String) -> (ImportedFeed?, ImportedShowName?) {
        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        let title = name.isEmpty ? nil : name
        let first = parts[0].trimmingCharacters(in: .whitespaces)
        if let url = URL(string: first).flatMap(feedLink) { return (ImportedFeed(feedURL: url, title: title), nil) }
        if let feed = appleFeed(id: first, title: title) { return (feed, nil) }
        return (nil, title.map { ImportedShowName(title: $0, publisher: nil) })
    }

    /// "The Daily" from `The Daily by The New York Times (`.
    private static func showTitle(before link: Substring) -> String? {
        var title = link.trimmingCharacters(in: .whitespaces)
        if title.hasSuffix("(") { title = title.dropLast().trimmingCharacters(in: .whitespaces) }
        if let by = title.range(of: " by ", options: .backwards) { title = String(title[..<by.lowerBound]) }
        return title.isEmpty ? nil : title
    }

    /// Shortcuts wraps a Podcast's parts in Unicode direction isolates (U+2066–U+2069).
    private static func withoutDirectionMarks(_ line: String) -> String {
        let marks: Set<Unicode.Scalar> = ["\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{200E}", "\u{200F}"]
        let kept = line.unicodeScalars.filter { !marks.contains($0) }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    }

    private static func feedLink(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "feed", "itpc", "pcast"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }

    private static func appleFeed(id: String, title: String?) -> ImportedFeed? {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        guard (6...12).contains(trimmed.count), trimmed.allSatisfy(\.isASCIIDigit),
              let url = URL(string: "https://podcasts.apple.com/podcast/id\(trimmed)") else { return nil }
        return ImportedFeed(feedURL: url, title: title)
    }
}

/// What a show link points at, when it isn't a feed itself.
public nonisolated enum ShowLink: Sendable, Equatable {
    /// `podcasts.apple.com/…/id1234567890`
    case apple(id: Int)
    /// `open.spotify.com/show/<id>`
    case spotify(URL)
    case feed(URL)

    public init(_ url: URL) {
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("podcasts.apple.com") || host.hasSuffix("itunes.apple.com"),
           let idComponent = url.pathComponents.last(where: { $0.hasPrefix("id") }),
           let id = Int(idComponent.dropFirst(2)) {
            self = .apple(id: id)
        } else if host == "open.spotify.com", url.pathComponents.contains("show") {
            self = .spotify(url)
        } else {
            self = .feed(url)
        }
    }
}

private nonisolated extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
