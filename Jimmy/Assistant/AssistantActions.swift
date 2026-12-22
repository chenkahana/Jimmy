import Foundation
import JimmyKit

/// What the on-device assistant's tools (`AssistantTools.swift`) are allowed to do to the app,
/// kept behind a protocol so tests exercise each tool's argument-parsing and matching logic
/// against a fake instead of a real `Store`, `Playback`, or network search. `AppModel` conforms in
/// `Jimmy/App/AppModel+Assistant.swift`.
///
/// Destructive actions (`unsubscribe`, `clearQueue`) are reachable here, but the tools that call
/// them never call them directly from the model's tool call — see `AssistantConfirmationBroker`.
@MainActor
protocol AssistantActions: AnyObject, Sendable {
    /// Podcasts in the user's library, for show-name search and subscribe/unsubscribe lookups.
    func libraryPodcasts() async -> [JimmyKit.Podcast]
    /// Episodes across every subscribed podcast, for `play`/`queue` matching.
    func libraryEpisodes() async -> [JimmyKit.Episode]

    /// Loads `episode` and starts playing it (`AppModel.play`).
    func playNow(_ episode: JimmyKit.Episode) async
    /// Adds `episode` to the queue — at the end, or right after the episode in the player if `playNext`.
    func queueEpisode(_ episode: JimmyKit.Episode, playNext: Bool) async
    /// Empties the queue. Only ever called after the user has confirmed.
    func clearQueue() async
    /// The queue's episodes, in play order.
    func currentQueue() -> [JimmyKit.Episode]
    /// What's playing right now, if anything.
    func nowPlayingEpisode() -> JimmyKit.Episode?

    /// Apple Podcasts search (title/author/feed), for the `search` and `subscribe` tools.
    func searchApplePodcasts(query: String) async -> [AssistantPodcastResult]
    /// Subscribes to `feedURL`.
    func subscribe(feedURL: URL) async throws -> JimmyKit.Podcast
    /// Unsubscribes from `podcastID`. Only ever called after the user has confirmed.
    func unsubscribe(_ podcastID: UUID) async

    /// Starts the sleep timer for `minutes` minutes, or — when `minutes` is `nil` — at the end of
    /// the current episode.
    func setSleepTimer(minutes: Int?)
}

/// A trimmed-down Apple Podcasts search hit: just what the assistant's tools need, so they don't
/// have to depend on the legacy `PodcastSearchResult`/`iTunesSearchService` types directly.
struct AssistantPodcastResult: Sendable, Equatable {
    let title: String
    let author: String
    let feedURL: URL
}

/// Matches a person's spoken query ("the latest Daily", "Radiolab") against the library's
/// episodes: the newest episode of a show called exactly that, then an episode whose own title
/// contains the query, then the newest episode of a podcast whose name contains it. Pure and synchronous so it's trivially
/// testable without touching `AssistantActions`.
nonisolated enum AssistantEpisodeMatcher {
    static func bestMatch(
        for query: String,
        episodes: [JimmyKit.Episode],
        podcasts: [JimmyKit.Podcast]
    ) -> JimmyKit.Episode? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }

        // A show's own name means its newest episode, even when an old episode has that name in
        // its title: asked for "the latest episode of Planet Money", the model passes "Planet Money".
        if let podcast = podcast(named: needle, in: podcasts) {
            return newestEpisode(of: podcast, in: episodes)
        }

        let words = needle.hasPrefix("the ") ? String(needle.dropFirst(4)) : needle
        var showsAfterLead: [String] = []
        if let prefix = ["latest ", "newest "].first(where: { words.hasPrefix($0) }) {
            let rest = String(words.dropFirst(prefix.count))
            let show = rest.hasSuffix(" episode") ? String(rest.dropLast(" episode".count)) : rest
            let lead = ["episode of ", "episode from ", "from "].first { rest.hasPrefix($0) }
            // The words as given come first: "episode" can be part of the show's own name.
            if let podcast = podcast(named: rest, in: podcasts) ?? podcast(named: show, in: podcasts) {
                return newestEpisode(of: podcast, in: episodes)
            }
            if let lead {
                showsAfterLead = [rest, show].map { String($0.dropFirst(lead.count)) }
            } else if let podcast = bestMatchingPodcast(for: show, podcasts: podcasts) {
                return newestEpisode(of: podcast, in: episodes)
            }
        }

        // "latest episode of X". Tried after a show or an episode called exactly the words as given,
        // since either can have "From" in its own name, and only for a show called exactly X, give
        // or take "The": playing another show's episode is worse than finding none.
        if let exactTitle = episodes.first(where: { normalized($0.title) == needle }) {
            return exactTitle
        }
        if !showsAfterLead.isEmpty {
            return showsAfterLead.lazy.compactMap { podcast(named: $0, in: podcasts) }.first
                .flatMap { newestEpisode(of: $0, in: episodes) }
        }

        if let titleMatch = episodes.first(where: { $0.title.lowercased().contains(needle) }) {
            return titleMatch
        }

        guard let podcast = bestMatchingPodcast(for: needle, podcasts: podcasts) else { return nil }
        return newestEpisode(of: podcast, in: episodes)
    }

    /// The show called exactly `name`, else one that differs only by a leading "The": with both
    /// "Daily" and "The Daily" in the library, each name finds its own show.
    private static func podcast(named name: String, in podcasts: [JimmyKit.Podcast]) -> JimmyKit.Podcast? {
        guard !withoutThe(name).isEmpty else { return nil }
        return podcasts.first { [$0.title, $0.cleanTitle].contains { normalized($0) == normalized(name) } }
            ?? podcasts.first { [$0.title, $0.cleanTitle].contains { withoutThe($0) == withoutThe(name) } }
    }

    private static func normalized(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func withoutThe(_ title: String) -> String {
        let name = normalized(title)
        return name.hasPrefix("the ") ? String(name.dropFirst(4)) : name
    }

    private static func newestEpisode(of podcast: JimmyKit.Podcast, in episodes: [JimmyKit.Episode]) -> JimmyKit.Episode? {
        episodes.filter { $0.podcastID == podcast.id }
            .max { ($0.publishedDate ?? .distantPast) < ($1.publishedDate ?? .distantPast) }
    }

    static func bestMatchingPodcast(for query: String, podcasts: [JimmyKit.Podcast]) -> JimmyKit.Podcast? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        return podcast(named: needle, in: podcasts) ?? podcasts.first {
            $0.title.lowercased().contains(needle) || $0.cleanTitle.lowercased().contains(needle)
        }
    }
}
