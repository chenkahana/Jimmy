import Foundation

/// Bringing another app's listening history onto the shows the listener already follows in
/// Jimmy, without following anything new: Apple's `Podcasts Playstate.csv`, or Podcast Export's
/// `Listening History.json` read for its episodes only.
public nonisolated enum HistoryOnlyImport {
    /// What an import did.
    public struct Summary: Sendable, Equatable {
        /// History entries in the file.
        public var entries = 0
        /// Entries that found their episode in Jimmy.
        public var matched = 0
        public var markedPlayed = 0
        public var inProgress = 0
        /// Entries for shows the listener does not follow in Jimmy. They are never followed.
        public var notFollowed = 0
        /// Entries for followed shows whose episode could not be found in the feed.
        public var notFound = 0
        /// Matched episodes whose write failed.
        public var failed = 0
        /// Entries for followed shows whose stored episodes couldn't be read.
        public var unreadable = 0

        public init() {}

        public var skipped: Int { notFollowed + notFound }
    }

    /// The history entries in an Apple privacy export Playstate file or a Podcast Export history file.
    /// - Throws: `ImportError.malformed` for anything else.
    public static func history(from data: Data) throws -> [ImportedEpisodeState] {
        if ApplePlaystateParser.recognizes(data) { return try ApplePlaystateParser.parse(data: data).history }
        if PodcastExportParser.recognizes(data) { return try PodcastExportParser.parse(data: data).history }
        throw ImportError.malformed
    }

    /// Entries grouped by the followed show they belong to, matched by feed URL (ignoring
    /// `http` versus `https` and `www.`) or, for entries with no feed, by show title.
    public static func group(
        _ history: [ImportedEpisodeState],
        podcasts: [Podcast]
    ) -> (byPodcast: [UUID: [ImportedEpisodeState]], notFollowed: Int) {
        var podcastByKey: [String: UUID] = [:]
        for podcast in podcasts {
            for key in [feedKey(podcast.feedURL), titleKey(podcast.title)] where podcastByKey[key] == nil {
                podcastByKey[key] = podcast.id
            }
        }
        var byPodcast: [UUID: [ImportedEpisodeState]] = [:]
        var notFollowed = 0
        for state in history {
            let key = state.feedURL.map(feedKey) ?? state.podcastTitle.map(titleKey)
            guard let key, let podcastID = podcastByKey[key] else {
                notFollowed += 1
                continue
            }
            byPodcast[podcastID, default: []].append(state)
        }
        return (byPodcast, notFollowed)
    }

    /// Entries that name their episode by GUID, given the enclosure, title and date of the feed item
    /// with that GUID, so `EpisodeMatcher` finds the stored episode. Others are returned as they are.
    public static func resolvingGUIDs(
        _ history: [ImportedEpisodeState],
        in feed: ParsedFeed
    ) -> [ImportedEpisodeState] {
        var itemByGUID: [String: Episode] = [:]
        for episode in feed.episodes {
            guard let guid = feed.guids[episode.id] else { continue }
            itemByGUID[guid] = itemByGUID[guid] ?? episode
        }
        return history.map { state in
            guard let guid = state.guid, let item = itemByGUID[guid] else { return state }
            var resolved = state
            resolved.title = item.title
            resolved.enclosureURL = item.audioURL
            resolved.publishedDate = item.publishedDate
            return resolved
        }
    }

    /// A feed URL without its scheme or a leading `www.`: Apple keeps the `http://` address a
    /// show was first followed at, where Jimmy may have the `https://` one.
    static func feedKey(_ url: URL) -> String {
        var key = FeedURLNormalizer.key(for: url)
        if let scheme = key.range(of: "://") { key.removeSubrange(key.startIndex..<scheme.upperBound) }
        if key.hasPrefix("www.") { key.removeFirst(4) }
        return key
    }

    private static func titleKey(_ title: String) -> String {
        "title:" + TitleNormalizer.key(title)
    }
}
