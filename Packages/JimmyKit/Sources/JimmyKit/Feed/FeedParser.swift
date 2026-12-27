import CryptoKit
import Foundation

/// The result of parsing one RSS 2.0 or Atom feed document.
nonisolated public struct ParsedFeed: Sendable {
    /// Podcast-level (channel/feed) metadata.
    nonisolated public struct PodcastInfo: Sendable, Equatable {
        public var title: String?
        public var author: String?
        public var description: String?
        public var artworkURL: URL?
        /// `itunes:new-feed-url` — set when the publisher has migrated the feed elsewhere.
        public var newFeedURL: URL?
        /// The show's website: RSS `<link>`, or an Atom alternate link.
        public var siteURL: URL?
        /// `itunes:block` is set, so the publisher doesn't want the feed listed.
        public var isUnlisted = false

        public init(
            title: String? = nil,
            author: String? = nil,
            description: String? = nil,
            artworkURL: URL? = nil,
            newFeedURL: URL? = nil,
            siteURL: URL? = nil,
            isUnlisted: Bool = false
        ) {
            self.title = title
            self.author = author
            self.description = description
            self.artworkURL = artworkURL
            self.newFeedURL = newFeedURL
            self.siteURL = siteURL
            self.isUnlisted = isUnlisted
        }
    }

    public var podcast: PodcastInfo
    public var episodes: [Episode]
    /// `podcast:transcript` for episodes that declared one, keyed by that episode's id.
    public var transcripts: [UUID: Transcript]
    /// `podcast:chapters` URL (a chapters-JSON file, fetched and parsed separately) for
    /// episodes that declared one, keyed by that episode's id.
    public var chaptersURLs: [UUID: URL]
    /// The item's `<guid>` (RSS) or `<id>` (Atom), keyed by that episode's id. Other
    /// apps' history names episodes by it, so an import reads it from a fresh fetch.
    public var guids: [UUID: String]
    /// Publisher IDs in `episodes` order, before the enclosure-derived UUID map can alias items.
    public var publisherItemGUIDs: [String?]
    /// Each episode's GUID and own public page, for sharing. Items that share an episode id but
    /// disagree get neither, and a page several items point at isn't any one episode's.
    public var links: [UUID: EpisodeShareLinks]
    /// The document broke off or broke down partway, so later episodes and show fields may be missing.
    public var isPartial = false

    /// Whether any item has a GUID or audio address in `known`.
    func hasItem(in known: Set<String>) -> Bool {
        publisherItemGUIDs.contains { $0.map(known.contains) ?? false }
            || episodes.contains { $0.audioURL.map { known.contains($0.absoluteString) } ?? false }
    }

    /// The GUIDs that only one episode has, by episode ID.
    public var uniqueGUIDs: [UUID: String] {
        let counts = Dictionary(publisherItemGUIDs.compactMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
        let pairs = zip(episodes, publisherItemGUIDs).compactMap { episode, guid in
            guid.flatMap { counts[$0] == 1 ? (episode.id, $0) : nil }
        }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    public init(
        podcast: PodcastInfo,
        episodes: [Episode],
        transcripts: [UUID: Transcript] = [:],
        chaptersURLs: [UUID: URL] = [:],
        guids: [UUID: String] = [:],
        publisherItemGUIDs: [String?] = [],
        links: [UUID: EpisodeShareLinks] = [:]
    ) {
        self.podcast = podcast
        self.episodes = episodes
        self.transcripts = transcripts
        self.chaptersURLs = chaptersURLs
        self.guids = guids
        self.publisherItemGUIDs = publisherItemGUIDs
        self.links = links
    }

    /// The newest episode date, leaving out dates more than a day ahead: one episode dated 2099 would
    /// otherwise keep its show first in the Library until then.
    public func latestEpisodeDate(now: Date = Date()) -> Date? {
        let limit = Self.latestPlausibleDate(now: now)
        return episodes.compactMap(\.publishedDate).filter { $0 <= limit }.max()
    }

    static func latestPlausibleDate(now: Date = Date()) -> Date { now.addingTimeInterval(86_400) }
}

/// Errors thrown by ``FeedParser``.
nonisolated public enum FeedError: Error, Sendable, Equatable {
    /// The XML could not be parsed to completion. `reason` is the underlying
    /// `XMLParser` error description, kept for diagnostics/logging.
    case malformed(reason: String)
    /// The document isn't RSS or Atom: a web page, for example.
    case notAFeed
}

extension FeedError: LocalizedError {
    public nonisolated var errorDescription: String? {
        switch self {
        case .malformed: String(localized: "This show's feed is damaged and can't be read.", bundle: .module)
        case .notAFeed: String(localized: "This address isn't a podcast feed.", bundle: .module)
        }
    }
}

// CI timing only: a changed file, to measure a warm cache on a real edit.
/// Streaming RSS 2.0 / Atom parser.
///
/// One Foundation `XMLParser` implementation for both formats. It uses SAX-style
/// callbacks rather than loading a DOM, so large feeds can be read without retaining
/// a second in-memory copy as an XML tree.
///
/// ## Policy decisions (see Feed/ README / PR description for detail)
/// - **Malformed XML**: stray `&` characters are escaped and the document is parsed once more, then
///   once with tags that a title never closes read as its text.
///   If it still fails, the episodes that were complete are returned with
///   ``ParsedFeed/isPartial`` set. With none, it throws ``FeedError/malformed(reason:)``.
/// - **Items without a playable enclosure**: kept, with `audioURL == nil`, rather than
///   dropped. `ConcreteRSSParser` technically falls back to the item's `<link>` as an
///   `audioURL` when there's no enclosure, which usually makes the item survive anyway —
///   but that `<link>` is the episode's web page, not audio, so treating it as playable
///   audio is a pre-existing bug, not a case worth preserving. We don't replicate it.
/// - **`content:encoded`**: when present, used as the episode description in place of
///   plain `<description>` (richer HTML body — a common RSS convention); falls back to
///   `<description>` when there's no `content:encoded`.
nonisolated public enum FeedParser: Sendable {
    /// Raise this when a parser change should reach feeds that haven't changed: saved validators from
    /// another version aren't used, so every feed is fetched and parsed again.
    static let version = 1

    public static func fingerprint(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Parses `data` as an RSS 2.0 or Atom feed.
    ///
    /// - Parameters:
    ///   - data: The raw feed document.
    ///   - podcastID: The id to stamp onto every parsed `Episode.podcastID`.
    ///   - feedURL: The feed's own URL — used as an input to episode/podcast ID
    ///     generation and as the base for relative chapter/transcript links.
    /// - Throws: ``FeedError/malformed(reason:)`` if no episode can be read from broken XML, and
    ///   ``FeedError/notAFeed`` if the document is something else.
    public static nonisolated func parse(data: Data, podcastID: UUID, feedURL: URL) throws -> ParsedFeed {
        var (handler, error) = run(data, podcastID: podcastID, feedURL: feedURL)
        if error != nil, handler.hasFeedRoot, let repaired = StrayAmpersands.escaped(in: data) {
            (handler, error) = run(repaired, podcastID: podcastID, feedURL: feedURL)
        }
        if error != nil, handler.hasFeedRoot,
           let repaired = TitleMarkup.escaped(in: StrayAmpersands.escaped(in: data) ?? data) {
            let retry = run(repaired, podcastID: podcastID, feedURL: feedURL)
            // A feed that is also cut off, or broken elsewhere, keeps the attempt that read more.
            if retry.error == nil || retry.0.episodeCount > handler.episodeCount { (handler, error) = retry }
        }
        guard handler.hasFeedRoot else { throw FeedError.notAFeed }
        var result = handler.makeResult()
        if let error {
            guard !result.episodes.isEmpty else { throw FeedError.malformed(reason: error) }
            result.isPartial = true
        }
        return result
    }

    private static func run(_ data: Data, podcastID: UUID, feedURL: URL) -> (FeedXMLHandler, error: String?) {
        let handler = FeedXMLHandler(podcastID: podcastID, feedURL: feedURL)
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = handler
        guard !xmlParser.parse() else { return (handler, nil) }
        return (handler, xmlParser.parserError?.localizedDescription ?? "Unknown XML parsing error")
    }
}

// MARK: - XML handling

/// Stateful `XMLParserDelegate`. Not isolated to any actor: `XMLParser.parse()` runs
/// synchronously on whatever thread/task calls it and drives this delegate directly —
/// there is never a hop, so there is nothing for actor isolation to protect here.
private nonisolated final class FeedXMLHandler: NSObject, XMLParserDelegate {
    private let podcastID: UUID
    private let feedURL: URL

    private(set) var hasFeedRoot = false

    private var elementStack: [String] = []
    private var textBuffer = ""

    private var isInItem = false
    private var itemDepth = 0
    private var isInAuthor = false
    /// Stack depth of the <channel> (RSS) or <feed> (Atom) element itself; podcast-level
    /// fields and <item>/<entry> are both direct children, i.e. at `channelDepth + 1`.
    private var channelDepth: Int?

    // Per-episode state, reset at the start of every <item>/<entry>.
    private var title = ""
    private var descriptionText = ""
    private var contentEncodedText = ""
    private var pubDateText = ""
    private let dateParser = FeedDateParser()
    private var durationText = ""
    private var audioURLString: String?
    private var artworkURLString: String?
    private var transcriptURLString: String?
    private var transcriptTypeString: String?
    private var chaptersURLString: String?
    private var guid = ""
    private var isGUIDPermalink = false
    private var pageURLString: String?

    // Channel/feed-level state.
    private var podcastTitle = ""
    private var podcastAuthor = ""
    private var podcastDescription = ""
    private var podcastArtworkURLString: String?
    private var newFeedURLString: String?
    private var siteURLString: String?
    private var isUnlisted = false

    private var episodes: [Episode] = []
    var episodeCount: Int { episodes.count }
    private var transcripts: [UUID: Transcript] = [:]
    private var chaptersURLs: [UUID: URL] = [:]
    private var guids: [UUID: String] = [:]
    private var publisherItemGUIDs: [String?] = []
    private var links: [UUID: EpisodeShareLinks] = [:]

    init(podcastID: UUID, feedURL: URL) {
        self.podcastID = podcastID
        self.feedURL = feedURL
    }

    func makeResult() -> ParsedFeed {
        ParsedFeed(
            podcast: ParsedFeed.PodcastInfo(
                title: podcastTitle.isEmpty ? nil : podcastTitle,
                author: podcastAuthor.isEmpty ? nil : podcastAuthor,
                description: podcastDescription.isEmpty ? nil : podcastDescription,
                artworkURL: podcastArtworkURLString.flatMap { URL(string: $0) }.map(SecureURL.upgraded),
                newFeedURL: webURL(newFeedURLString),
                siteURL: PublicLink.page(webURL(siteURLString)),
                isUnlisted: isUnlisted
            ),
            episodes: episodes,
            transcripts: transcripts,
            chaptersURLs: chaptersURLs,
            guids: guids, publisherItemGUIDs: publisherItemGUIDs,
            links: linksWithoutSharedPages()
        )
    }

    private func linksWithoutSharedPages() -> [UUID: EpisodeShareLinks] {
        let uses = Dictionary(links.values.compactMap(\.pageURL).map { ($0, 1) }, uniquingKeysWith: +)
        return links.mapValues { link in
            var link = link
            if let page = link.pageURL, uses[page, default: 0] > 1 { link.pageURL = nil }
            return link
        }
    }

    private func webURL(_ string: String?) -> URL? {
        guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
        return URL(string: string, relativeTo: feedURL)?.absoluteURL
    }

    // MARK: XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if !hasFeedRoot {
            hasFeedRoot = ["rss", "rdf:rdf", "feed"].contains(elementName.lowercased())
            guard hasFeedRoot else { return parser.abortParsing() }
        }
        elementStack.append(elementName)
        textBuffer = ""

        switch elementName {
        case "channel", "feed":
            if channelDepth == nil {
                channelDepth = elementStack.count
            }

        case "item", "entry":
            isInItem = true
            itemDepth = elementStack.count
            resetEpisodeState()

        case "enclosure":
            guard isInItem, elementStack.count == itemDepth + 1 else { break }
            if let url = attributeDict["url"], !url.isEmpty {
                audioURLString = url
            }

        case "link":
            // Atom represents the audio enclosure as <link rel="enclosure" href="...">, and the web
            // page as a link that is "alternate" or has no rel.
            guard let href = attributeDict["href"], !href.isEmpty else { break }
            let isAlternate = ["alternate", nil].contains(attributeDict["rel"])
            if isInItem, elementStack.count == itemDepth + 1 {
                if attributeDict["rel"] == "enclosure" {
                    audioURLString = href
                } else if isAlternate, pageURLString == nil {
                    pageURLString = href
                }
            } else if !isInItem, isAlternate, siteURLString == nil, channelDepth.map({ elementStack.count == $0 + 1 }) == true {
                siteURLString = href
            }

        case "guid":
            guard isInItem, elementStack.count == itemDepth + 1 else { break }
            isGUIDPermalink = attributeDict["isPermaLink"]?.lowercased() == "true"

        case "itunes:image":
            if let href = attributeDict["href"] {
                if isInItem, elementStack.count == itemDepth + 1 {
                    artworkURLString = href
                } else if !isInItem {
                    podcastArtworkURLString = href
                }
            }

        case "podcast:transcript":
            guard isInItem, elementStack.count == itemDepth + 1 else { break }
            // Take the first transcript only, matching ConcreteRSSParser.
            if transcriptURLString == nil, let url = attributeDict["url"] {
                transcriptURLString = url
                transcriptTypeString = attributeDict["type"]
            }

        case "podcast:chapters":
            guard isInItem, elementStack.count == itemDepth + 1 else { break }
            if let url = attributeDict["url"] {
                chaptersURLString = url
            }

        case "author":
            if !isInItem {
                isInAuthor = true
            }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let string = String(data: CDATABlock, encoding: .utf8) {
            textBuffer += string
        } else if let string = String(data: CDATABlock, encoding: .utf16) {
            textBuffer += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        defer {
            if !elementStack.isEmpty { elementStack.removeLast() }
        }

        // Only attribute to the field directly enclosing text, not nested elements that
        // happen to share a name (relevant when recovering text inside a malformed item).
        let isDirectItemChild = isInItem && elementStack.count == itemDepth + 1
        let isDirectChannelChild = !isInItem && channelDepth.map { elementStack.count == $0 + 1 } ?? false

        let text = textBuffer
        textBuffer = ""

        if elementName == "item" || elementName == "entry" {
            finishEpisode()
            isInItem = false
            return
        }

        if isInItem {
            guard isDirectItemChild else { return }
            switch elementName {
            case "title":
                title = text
            case "description", "summary":
                descriptionText = text
            case "content:encoded", "content":
                contentEncodedText = text
            case "pubDate", "updated", "published":
                pubDateText = text
            case "itunes:duration":
                durationText = text
            case "guid", "id":
                guid = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "link":
                if !text.isEmpty { pageURLString = text }
            default:
                break
            }
        } else {
            if elementName == "author" {
                isInAuthor = false
                return
            }
            if isInAuthor {
                if elementName == "name", podcastAuthor.isEmpty {
                    podcastAuthor = text
                }
                return
            }
            guard isDirectChannelChild else { return }
            switch elementName {
            case "title":
                podcastTitle = text
            case "itunes:author":
                podcastAuthor = text
            case "description", "subtitle":
                podcastDescription = text
            case "itunes:new-feed-url":
                newFeedURLString = text
            case "link":
                if !text.isEmpty { siteURLString = text }
            case "itunes:block":
                isUnlisted = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "yes"
            default:
                break
            }
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        // XMLParser calls this once and stops; FeedParser.parse(_:) reads it from the
        // `xmlParser.parse()` return value / `parserError`. An item still open here was never
        // finished, so it isn't in `episodes`.
    }

    // MARK: - Episode construction

    private func resetEpisodeState() {
        title = ""
        descriptionText = ""
        contentEncodedText = ""
        pubDateText = ""
        durationText = ""
        audioURLString = nil
        artworkURLString = nil
        transcriptURLString = nil
        transcriptTypeString = nil
        chaptersURLString = nil
        guid = ""
        isGUIDPermalink = false
        pageURLString = nil
    }

    private func finishEpisode() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        let audioURL = audioURLString
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }

        let publishedDate = dateParser.date(from: pubDateText)

        let episodeID = FeedIDs.generateEpisodeID(
            feedURL: feedURL,
            audioURL: audioURL,
            title: trimmedTitle,
            publishedDate: publishedDate
        )

        let description = contentEncodedText.isEmpty ? descriptionText : contentEncodedText

        let episode = Episode(
            id: episodeID,
            podcastID: podcastID,
            title: trimmedTitle,
            audioURL: audioURL,
            publishedDate: publishedDate,
            duration: FeedDurationParser.duration(from: durationText),
            artworkURL: artworkURLString.flatMap { URL(string: $0) }.map(SecureURL.upgraded),
            description: description.isEmpty ? nil : description
        )
        episodes.append(episode)
        publisherItemGUIDs.append(guid.isEmpty ? nil : guid)

        if let transcriptURLString, let transcriptURL = URL(string: transcriptURLString, relativeTo: feedURL)?.absoluteURL {
            let format = FeedTranscriptFormat.format(forMIMEType: transcriptTypeString, url: transcriptURL)
            transcripts[episodeID] = Transcript(episodeID: episodeID, url: transcriptURL, format: format)
        }

        if let chaptersURLString, let chaptersURL = URL(string: chaptersURLString, relativeTo: feedURL)?.absoluteURL {
            chaptersURLs[episodeID] = chaptersURL
        }

        if !guid.isEmpty {
            guids[episodeID] = guid
        }

        let page = webURL(pageURLString)
        let link = EpisodeShareLinks(
            guid: guid.isEmpty ? nil : guid,
            pageURL: PublicLink.page(page, audioURL: audioURL)
                ?? (isGUIDPermalink ? PublicLink.page(URL(string: guid), audioURL: audioURL) : nil),
            spotifyURL: SpotifyLink.url(page, kind: .episode)
        )
        links[episodeID] = links[episodeID].map { $0 == link ? link : EpisodeShareLinks() } ?? link
    }
}

// MARK: - Duration parsing

nonisolated enum FeedDurationParser {
    /// Parses `itunes:duration` in seconds, `MM:SS`, or `HH:MM:SS` form.
    static func duration(from string: String) -> TimeInterval? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let components = trimmed.split(separator: ":").map(String.init)
        switch components.count {
        case 3:
            guard let hours = Double(components[0]),
                  let minutes = Double(components[1]),
                  let seconds = Double(components[2]) else { return nil }
            return hours * 3600 + minutes * 60 + seconds
        case 2:
            guard let minutes = Double(components[0]),
                  let seconds = Double(components[1]) else { return nil }
            return minutes * 60 + seconds
        case 1:
            return Double(components[0])
        default:
            return nil
        }
    }
}

// MARK: - Date parsing

private nonisolated final class FeedDateParser {
    /// RFC 822 formats (numeric and named timezones), plus the non-RFC formats the
    /// legacy parsers (`ConcreteRSSParser` / `EpisodeService` / `AdvancedRSSParser`)
    /// accept, plus ISO 8601 (RSS `content:encoded`-adjacent feeds and Atom `<updated>`).
    private static let formats = [
        "E, d MMM yyyy HH:mm:ss Z",
        "E, d MMM yyyy HH:mm:ss zzz",
        "E, d MMM yyyy HH:mm:ss z",
        "yyyy-MM-dd'T'HH:mm:ssZ",
        "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
        "E, d MMM yyyy HH:mm",
        "MMMM d, yyyy",
        "yyyy-MM-dd",
    ]

    /// One document owns the cache, so parallel feed refreshes never share mutable formatters.
    private var formatters: [Int: DateFormatter] = [:]

    func date(from string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Keep the existing format order. Lazily create only the formats this feed needs.
        for (index, format) in Self.formats.enumerated() {
            let formatter: DateFormatter
            if let existing = formatters[index] {
                formatter = existing
            } else {
                formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                // No-zone formats read as UTC; explicit offsets remain authoritative.
                formatter.timeZone = TimeZone(identifier: "UTC")
                formatter.dateFormat = format
                formatters[index] = formatter
            }
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }
}

// MARK: - Transcript format

nonisolated enum FeedTranscriptFormat {
    static func format(forMIMEType mimeType: String?, url: URL) -> TranscriptFormat {
        switch mimeType?.lowercased() {
        case "text/vtt":
            return .vtt
        case "application/x-subrip", "text/srt":
            return .srt
        case "application/json":
            return .json
        default:
            break
        }
        switch url.pathExtension.lowercased() {
        case "vtt": return .vtt
        case "srt": return .srt
        default: return .json
        }
    }
}
