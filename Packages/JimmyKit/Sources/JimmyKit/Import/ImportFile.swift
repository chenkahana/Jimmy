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
/// one per line or mixed into prose (a Shortcuts result, a note, a message). A line that is only
/// an Apple Podcasts id counts as that show's page. The shortcut sends `<feed URL>\t<name>` per
/// show (`<id>\t<name>` from older copies): the name is the fallback search when the first column
/// is empty or doesn't resolve, and a show with neither arrives as `\t<name>`.
public nonisolated enum LinkTextParser {
    public static func parse(_ text: String) -> ImportResult {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return ImportResult(feeds: [], skipped: [])
        }
        let lines = text.components(separatedBy: .newlines)
        let shortcutLines = lines.filter { $0.contains("\t") }
        let prose = lines.filter { !$0.contains("\t") }.joined(separator: "\n")
        let range = NSRange(prose.startIndex..., in: prose)
        var candidates = detector.matches(in: prose, range: range).compactMap { match -> ImportedFeed? in
            match.url.flatMap(feedLink).map { ImportedFeed(feedURL: $0, title: nil) }
        }
        candidates += prose.components(separatedBy: CharacterSet(charactersIn: "\n,;")).compactMap { appleFeed(id: $0, title: nil) }
        var showNames: [ImportedShowName] = []
        for line in shortcutLines {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            let title = name.isEmpty ? nil : name
            let first = parts[0].trimmingCharacters(in: .whitespaces)
            if let url = URL(string: first).flatMap(feedLink) {
                candidates.append(ImportedFeed(feedURL: url, title: title))
            } else if let feed = appleFeed(id: first, title: title) {
                candidates.append(feed)
            } else if !name.isEmpty {
                showNames.append(ImportedShowName(title: name, publisher: nil))
            }
        }
        let (feeds, skipped) = FeedDeduplicator.deduplicate(candidates)
        return ImportResult(feeds: feeds, skipped: skipped, showNames: showNames)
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
