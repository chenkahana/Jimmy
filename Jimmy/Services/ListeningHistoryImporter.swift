import Foundation
import JimmyKit

/// Brings Apple Podcasts listening history onto the shows already followed in Jimmy: episodes
/// played there are marked played here, and episodes in progress keep their position. Shows that
/// aren't followed are skipped, never followed.
///
/// The file is Apple's `Podcasts Playstate.csv` (privacy.apple.com) or Podcast Export's
/// `Listening History.json`. Apple's file names episodes only by feed and GUID, and Jimmy doesn't
/// store GUIDs, so each show's feed is fetched once to read them.
enum ListeningHistoryImporter {
    static func importHistory(from url: URL, model: AppModel) async throws -> HistoryOnlyImport.Summary {
        guard let store = model.readyStore else { throw AppModelError.storeNotReady }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        let history = try HistoryOnlyImport.history(from: Data(contentsOf: url))

        var summary = HistoryOnlyImport.Summary()
        summary.entries = history.count
        let grouped = HistoryOnlyImport.group(history, podcasts: model.podcasts)
        summary.notFollowed = grouped.notFollowed

        let needingGUIDs = model.podcasts.filter { podcast in
            grouped.byPodcast[podcast.id]?.contains { $0.guid != nil } == true
        }
        let feeds = await withTaskGroup(of: (UUID, ParsedFeed?).self) { group in
            for podcast in needingGUIDs {
                group.addTask { (podcast.id, await feed(for: podcast)) }
            }
            var feeds: [UUID: ParsedFeed] = [:]
            for await (id, feed) in group { feeds[id] = feed }
            return feeds
        }

        for (podcastID, states) in grouped.byPodcast {
            let resolved = feeds[podcastID].map { HistoryOnlyImport.resolvingGUIDs(states, in: $0) } ?? states
            let episodes = (try? await store.episodes(podcastID: podcastID)) ?? []
            let existing = await LibraryImportSession.progress(of: episodes, in: store)
            let plan = HistoryPlan.make(states: resolved, episodes: episodes, existing: existing)
            for action in plan.actions {
                switch action {
                case .markPlayed(let id): try? await store.markPlayed(id)
                case .saveProgress(let progress): try? await store.saveProgress(progress)
                }
            }
            summary.matched += plan.matchedCount
            summary.markedPlayed += plan.playedCount
            summary.inProgress += plan.inProgressCount
            summary.notFound += plan.unmatchedCount
        }
        return summary
    }

    @concurrent
    private nonisolated static func feed(for podcast: JimmyKit.Podcast) async -> ParsedFeed? {
        let fetched = try? await FeedFetcher().fetch(from: podcast.feedURL, etag: nil, lastModified: nil)
        guard case .fetched(let data, _, _) = fetched else { return nil }
        return try? FeedParser.parse(data: data, podcastID: podcast.id, feedURL: podcast.feedURL)
    }
}
