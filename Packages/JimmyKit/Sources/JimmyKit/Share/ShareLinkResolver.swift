import Foundation

/// What the feed and earlier lookups say about a show's public links.
public nonisolated struct ShowShareLinks: Sendable, Equatable {
    public var siteURL: URL?
    /// Where the publisher says the feed has moved (`itunes:new-feed-url`).
    public var movedFeedURL: URL?
    /// The feed asks directories not to list it, as members-only feeds do.
    public var isUnlisted: Bool
    public var appleID: Int?
    public var spotifyURL: URL?

    public init(
        siteURL: URL? = nil, movedFeedURL: URL? = nil, isUnlisted: Bool = false, appleID: Int? = nil, spotifyURL: URL? = nil
    ) {
        self.siteURL = siteURL
        self.movedFeedURL = movedFeedURL
        self.isUnlisted = isUnlisted
        self.appleID = appleID
        self.spotifyURL = spotifyURL
    }
}

/// What the feed and earlier lookups say about an episode's public links.
public nonisolated struct EpisodeShareLinks: Sendable, Equatable {
    public var guid: String?
    public var pageURL: URL?
    public var appleURL: URL?
    public var spotifyURL: URL?

    public init(guid: String? = nil, pageURL: URL? = nil, appleURL: URL? = nil, spotifyURL: URL? = nil) {
        self.guid = guid
        self.pageURL = pageURL
        self.appleURL = appleURL
        self.spotifyURL = spotifyURL
    }
}

/// The show, or one episode of it, that someone asked to share.
public nonisolated struct ShareItem: Sendable {
    public struct EpisodeItem: Sendable {
        public var episode: Episode
        public var links: EpisodeShareLinks

        public init(episode: Episode, links: EpisodeShareLinks) {
            self.episode = episode
            self.links = links
        }
    }

    public var showTitle: String
    public var feedURL: URL
    public var showLinks: ShowShareLinks
    public var episode: EpisodeItem?

    public init(showTitle: String, feedURL: URL, showLinks: ShowShareLinks, episode: EpisodeItem? = nil) {
        self.showTitle = showTitle
        self.feedURL = feedURL
        self.showLinks = showLinks
        self.episode = episode
    }

    /// Nil when the feed is personal, members-only or not on the web. Nothing about such a show is
    /// looked up or shared, except a Spotify link the listener added.
    public var publicFeedURL: URL? {
        showLinks.isUnlisted ? nil : PublicLink.shareable(FeedURLNormalizer.fetchableURL(for: feedURL))
    }
}

/// A link that exists but isn't what the preferred source asked for, named for what it opens.
public nonisolated struct ShareAlternative: Sendable, Equatable {
    public var title: String
    public var url: URL
}

public nonisolated enum ShareUnavailableReason: Sendable, Equatable {
    case notFound, ambiguous, offline, rateLimited, notPublic, noEpisodePage, noSpotifyLink
    case feedUnreachable, invalidSpotifyLink

    public func message(isEpisode: Bool) -> String {
        switch self {
        case .notFound where isEpisode:
            String(localized: "Apple Podcasts has no match for this episode.", bundle: .module)
        case .notFound:
            String(localized: "Apple Podcasts has no match for this show.", bundle: .module)
        case .ambiguous where isEpisode:
            String(localized: "Apple Podcasts has more than one match for this episode, so Jimmy can't tell which is right.", bundle: .module)
        case .ambiguous:
            String(localized: "Apple Podcasts has more than one match for this show, so Jimmy can't tell which is right.", bundle: .module)
        case .offline:
            String(localized: "Apple Podcasts couldn't be reached. Check your connection and try again.", bundle: .module)
        case .rateLimited:
            String(localized: "Apple Podcasts is limiting lookups right now. Try again in a minute.", bundle: .module)
        case .notPublic:
            String(localized: "This show's feed is private or isn't on the web, so Jimmy won't share it.", bundle: .module)
        case .noEpisodePage:
            String(localized: "The publisher doesn't give this episode its own web page.", bundle: .module)
        case .noSpotifyLink where isEpisode:
            String(localized: "Jimmy doesn't have a Spotify link for this episode.", bundle: .module)
        case .noSpotifyLink:
            String(localized: "Jimmy doesn't have a Spotify link for this show.", bundle: .module)
        case .feedUnreachable:
            String(localized: "Jimmy couldn't read this show's feed to find its links. Check your connection and try again.", bundle: .module)
        case .invalidSpotifyLink where isEpisode:
            String(localized: "That isn't an open.spotify.com link to an episode.", bundle: .module)
        case .invalidSpotifyLink:
            String(localized: "That isn't an open.spotify.com link to a show.", bundle: .module)
        }
    }
}

public nonisolated enum ShareResolution: Sendable, Equatable {
    case link(URL)
    case unavailable(ShareUnavailableReason, alternatives: [ShareAlternative])
}

/// Turns a show or episode into one public URL at the chosen source, or says why it can't.
/// It never falls back to another source by itself, and never returns the audio URL.
public actor ShareLinkResolver {
    /// Any newly verified Apple metadata for the caller to save. A cache hit never renews it.
    public struct Result: Sendable {
        public var resolution: ShareResolution
        public var appleID: Int?
        public var appleEpisodeURL: URL?
    }

    private struct Miss { let reason: ShareUnavailableReason, expires: Date }
    private struct Failure: Error { let reason: ShareUnavailableReason }

    private let directory: PodcastDirectory
    private let now: @Sendable () -> Date
    private var misses: [String: Miss] = [:]

    public init(directory: PodcastDirectory = PodcastDirectory(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    public func resolve(_ item: ShareItem, source: ShareSource) async -> Result {
        var item = item
        var result = Result(resolution: .unavailable(.notPublic, alternatives: []))
        let reason: ShareUnavailableReason
        switch source {
        case .spotify:
            if let url = Self.spotifyURL(item) {
                result.resolution = .link(url)
                return result
            }
            reason = .noSpotifyLink
        case .rss:
            if let url = item.episode == nil ? item.publicFeedURL : Self.episodePage(item) {
                result.resolution = .link(url)
                return result
            }
            reason = item.publicFeedURL == nil ? .notPublic : .noEpisodePage
        case .applePodcasts:
            do {
                guard item.publicFeedURL != nil else { throw Failure(reason: .notPublic) }
                let showID: Int
                if let cached = item.showLinks.appleID {
                    showID = cached
                } else {
                    showID = try await appleShowID(item)
                    item.showLinks.appleID = showID
                    result.appleID = showID
                }
                guard let episode = item.episode else {
                    result.resolution = .link(Self.appleShowURL(showID))
                    return result
                }
                if let cached = episode.links.appleURL {
                    result.resolution = .link(cached)
                } else {
                    let url = try await appleEpisodeURL(episode, showID: showID)
                    result.appleEpisodeURL = url
                    result.resolution = .link(url)
                }
                return result
            } catch {
                reason = Self.reason(for: error)
            }
        }
        result.resolution = .unavailable(reason, alternatives: Self.alternatives(for: item, except: source))
        return result
    }

    // MARK: - Links already known

    /// Every link that needs no lookup. A show link offered for an episode says it's the show.
    public static func alternatives(for item: ShareItem, except source: ShareSource) -> [ShareAlternative] {
        var found: [ShareAlternative] = []
        func add(_ title: String, _ url: URL?) {
            guard let url, !found.contains(where: { $0.url == url }) else { return }
            found.append(ShareAlternative(title: title, url: url))
        }
        let isEpisode = item.episode != nil
        if isEpisode {
            if item.publicFeedURL != nil, source != .applePodcasts { add(String(localized: "Episode on Apple Podcasts", bundle: .module), item.episode?.links.appleURL) }
            if source != .spotify { add(String(localized: "Episode on Spotify", bundle: .module), item.episode?.links.spotifyURL) }
            if source != .rss { add(String(localized: "Episode Web Page", bundle: .module), episodePage(item)) }
        }
        if item.publicFeedURL != nil, isEpisode || source != .applePodcasts {
            add(String(localized: "Show on Apple Podcasts", bundle: .module), item.showLinks.appleID.map(appleShowURL))
        }
        if isEpisode || source != .spotify { add(String(localized: "Show on Spotify", bundle: .module), item.showLinks.spotifyURL) }
        if let feed = item.publicFeedURL {
            // Some feeds name themselves as the show's website.
            let site = publisherPage(item.showLinks.siteURL)
            if site.map(PublicLink.key) != PublicLink.key(feed) { add(String(localized: "Show Website", bundle: .module), site) }
            if isEpisode || source != .rss { add(String(localized: "Show RSS Feed", bundle: .module), feed) }
        }
        return found
    }

    private static func spotifyURL(_ item: ShareItem) -> URL? {
        item.episode.map(\.links.spotifyURL) ?? item.showLinks.spotifyURL
    }

    /// The episode's own page. Some feeds point every item at the show's page; that isn't one.
    private static func episodePage(_ item: ShareItem) -> URL? {
        guard item.publicFeedURL != nil, let episode = item.episode,
              let page = publisherPage(episode.links.pageURL, audioURL: episode.episode.audioURL) else { return nil }
        let showPages = [item.showLinks.siteURL, item.feedURL].compactMap { $0.map(PublicLink.key) }
        return showPages.contains(PublicLink.key(page)) ? nil : page
    }

    /// A provider URL belongs to its own source even when published as a feed item link.
    private static func publisherPage(_ url: URL?, audioURL: URL? = nil) -> URL? {
        guard let page = PublicLink.page(url, audioURL: audioURL),
              let host = page.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !["spotify.com", "podcasts.apple.com", "itunes.apple.com"].contains(where: {
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return nil }
        return page
    }

    static func appleShowURL(_ id: Int) -> URL {
        URL(string: "https://podcasts.apple.com/podcast/id\(id)") ?? URL(filePath: "/")
    }

    // MARK: - Apple Podcasts

    /// The listing whose feed is this show's feed. A matching title alone is never enough.
    private func appleShowID(_ item: ShareItem) async throws -> Int {
        guard let feed = item.publicFeedURL else { throw Failure(reason: .notPublic) }
        return try await remembering("show " + PublicLink.key(feed)) {
            let feeds = Set([feed, item.showLinks.movedFeedURL].compactMap { $0.map(PublicLink.key) })
            let ids = Set(try await self.directory.search(query: item.showTitle)
                .filter { feeds.contains(PublicLink.key($0.feedURL)) }.map(\.id))
            guard let id = ids.first else { throw Failure(reason: .notFound) }
            guard ids.count == 1 else { throw Failure(reason: .ambiguous) }
            return id
        }
    }

    /// The listed episode with this publisher GUID, or the exact enclosure if a GUID is missing.
    /// Title and date cannot establish that two episodes are the same.
    private func appleEpisodeURL(_ item: ShareItem.EpisodeItem, showID: Int) async throws -> URL {
        return try await remembering("episode \(showID) \(item.episode.id)") {
            let listed = try await self.directory.episodes(showID: showID)
            let matches = Self.matches(for: item, in: listed)
            guard let match = matches.first else { throw Failure(reason: .notFound) }
            guard Set(matches.map(\.id)).count == 1 else { throw Failure(reason: .ambiguous) }
            return match.url
        }
    }

    static func matches(for item: ShareItem.EpisodeItem, in listed: [PodcastDirectoryEpisode]) -> [PodcastDirectoryEpisode] {
        if let guid = item.links.guid {
            let exact = listed.filter { $0.guid == guid }
            if !exact.isEmpty { return exact }
        }
        let candidates = item.links.guid == nil ? listed : listed.filter { $0.guid == nil }
        guard let audioURL = item.episode.audioURL else { return [] }
        return candidates.filter { $0.audioURL == audioURL }
    }

    /// Repeating a share right after a miss doesn't ask Apple again. Being offline isn't remembered.
    private func remembering<Value: Sendable>(_ key: String, _ lookup: () async throws -> Value) async throws -> Value {
        if let miss = misses[key], miss.expires > now() { throw Failure(reason: miss.reason) }
        misses[key] = nil
        do {
            return try await lookup()
        } catch {
            let reason = Self.reason(for: error)
            let lifetime: TimeInterval? = switch reason {
            case .notFound, .ambiguous: 600
            case .rateLimited: 60
            default: nil
            }
            if let lifetime { misses[key] = Miss(reason: reason, expires: now().addingTimeInterval(lifetime)) }
            throw error
        }
    }

    private static func reason(for error: Error) -> ShareUnavailableReason {
        switch error {
        case let failure as Failure: failure.reason
        case PodcastDirectoryError.http(let status) where status == 403 || status == 429: .rateLimited
        default: .offline
        }
    }
}
