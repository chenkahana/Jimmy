import Foundation

/// Parses `Listening History.json` from Podcast Export (the open-source Mac app that reads
/// Apple Podcasts' local library). One file carries both the followed shows and every played
/// episode with its progress, so an Apple Podcasts listener with any Mac can bring played
/// state and in-progress episodes across — the only route that does so without Apple's
/// multi-day privacy data request.
///
/// Format: an object marked `"format": "podcast-export history 1"` with `shows` and
/// `episodes` arrays. Private feed addresses are left out of the JSON by the exporter (they
/// only appear in its OPML), so a followed show whose feed has a personal key arrives here
/// without a feed URL and is noted as skipped; importing the OPML alongside covers it.
public nonisolated enum PodcastExportParser {
    /// The exporter's own format marker, present since its first release.
    static let formatMarker = "podcast-export history"

    struct HistoryFile: Decodable {
        struct ShowEntry: Decodable {
            var id: String
            var title: String
            var feedURL: String?
            var following: Bool

            enum CodingKeys: String, CodingKey {
                case id, title, following
                case feedURL = "feed_url"
            }
        }

        struct EpisodeEntry: Decodable {
            var podcastID: String
            var show: String?
            var title: String
            var published: String?
            var positionSeconds: Int
            var finished: Bool
            var lastPlayed: String?
            var saved: Bool

            enum CodingKeys: String, CodingKey {
                case title, published, finished, saved, show
                case podcastID = "podcast_id"
                case positionSeconds = "position_seconds"
                case lastPlayed = "last_played"
            }
        }

        var format: String?
        var shows: [ShowEntry]
        var episodes: [EpisodeEntry]
    }

    /// Cheap pre-parse check for `ImportFile.kind(of:)`: the marker sits at the top of the file.
    public static func recognizes(_ data: Data) -> Bool {
        String(decoding: data.prefix(4096), as: UTF8.self).contains("\"\(formatMarker)")
    }

    /// - Throws: `ImportError.malformed` if the JSON cannot be decoded at all.
    public static func parse(data: Data) throws -> ImportResult {
        let file: HistoryFile
        do {
            file = try JSONDecoder().decode(HistoryFile.self, from: data)
        } catch {
            throw ImportError.malformed
        }

        var candidates: [ImportedFeed] = []
        var skipped: [Skipped] = []
        var feedByShowID: [String: URL] = [:]
        var titleByShowID: [String: String] = [:]

        for show in file.shows {
            titleByShowID[show.id] = show.title
            guard let feedString = show.feedURL,
                  let url = URL(string: feedString), url.scheme != nil, url.host != nil else {
                if show.following {
                    skipped.append(Skipped(reason: "no public feed in history file (private or Apple-hosted): \(show.title)"))
                }
                continue
            }
            feedByShowID[show.id] = url
            if show.following {
                candidates.append(ImportedFeed(feedURL: url, title: show.title))
            }
        }

        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime]

        var history: [ImportedEpisodeState] = []
        for episode in file.episodes {
            let feedURL = feedByShowID[episode.podcastID]
            if feedURL == nil && titleByShowID[episode.podcastID] == nil {
                skipped.append(Skipped(reason: "episode of an unknown show: \(episode.title)"))
                continue
            }
            let position = episode.positionSeconds > 0 ? TimeInterval(episode.positionSeconds) : nil
            history.append(ImportedEpisodeState(
                feedURL: feedURL,
                podcastTitle: episode.show ?? titleByShowID[episode.podcastID],
                title: episode.title,
                publishedDate: episode.published.flatMap { dates.date(from: $0) },
                position: position,
                isPlayed: episode.finished,
                updatedAt: episode.lastPlayed.flatMap { dates.date(from: $0) },
                isQueued: episode.saved
            ))
        }

        let (feeds, duplicateSkips) = FeedDeduplicator.deduplicate(candidates)
        return ImportResult(feeds: feeds, skipped: skipped + duplicateSkips, history: history)
    }
}
