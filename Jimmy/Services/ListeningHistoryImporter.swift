import Foundation
import JimmyKit

/// Brings Apple Podcasts listening history onto the shows already followed in Jimmy: episodes
/// played there are marked played here, and episodes in progress keep their position. Shows that
/// aren't followed are skipped, never followed.
///
/// The file is Apple's `Podcasts Playstate.csv` (privacy.apple.com) or Podcast Export's
/// `Listening History.json`. Apple's file names episodes only by feed and GUID, and Jimmy doesn't
/// store GUIDs, so each show's feed is fetched once to read them. Reading, matching and writing
/// all run off the main actor.
enum ListeningHistoryImporter {
    static func importHistory(from url: URL, model: AppModel) async throws -> HistoryOnlyImport.Summary {
        guard let store = model.readyStore else { throw AppModelError.storeNotReady }
        return try await importHistory(from: url, podcasts: model.podcasts, store: store)
    }

    @concurrent
    private nonisolated static func importHistory(
        from url: URL,
        podcasts: [JimmyKit.Podcast],
        store: Store
    ) async throws -> HistoryOnlyImport.Summary {
        let data: Data
        do {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            data = try Data(contentsOf: url)
        }
        let history = try HistoryOnlyImport.history(from: data)

        var summary = HistoryOnlyImport.Summary()
        summary.entries = history.count
        let grouped = HistoryOnlyImport.group(history, podcasts: podcasts)
        summary.notFollowed = grouped.notFollowed

        let shows = podcasts.compactMap { podcast in grouped.byPodcast[podcast.id].map { (podcast, $0) } }
        // What Jimmy knew when the import started; a row that changes after this wins over the import.
        let existing = try await store.allProgress()
            .reduce(into: [UUID: JimmyKit.Progress]()) { $0[$1.episodeID] = $1 }
        return await withTaskGroup(of: HistoryOnlyImport.Summary.self) { group in
            for (podcast, states) in shows {
                group.addTask {
                    await importShow(podcast, states: states, existing: existing, store: store)
                }
            }
            for await show in group {
                summary.matched += show.matched
                summary.markedPlayed += show.markedPlayed
                summary.inProgress += show.inProgress
                summary.notFound += show.notFound
                summary.failed += show.failed
                summary.unreadable += show.unreadable
            }
            return summary
        }
    }

    /// One show's history: matched against its stored episodes, then written one action at a time,
    /// each counted only once its write lands.
    @concurrent
    private nonisolated static func importShow(
        _ podcast: JimmyKit.Podcast,
        states: [ImportedEpisodeState],
        existing: [UUID: JimmyKit.Progress],
        store: Store
    ) async -> HistoryOnlyImport.Summary {
        var resolved = states
        if states.contains(where: { $0.guid != nil }), let feed = await feed(for: podcast) {
            resolved = HistoryOnlyImport.resolvingGUIDs(states, in: feed)
        }
        var summary = HistoryOnlyImport.Summary()
        let episodes: [JimmyKit.Episode]
        do {
            episodes = try await store.episodes(podcastID: podcast.id)
        } catch {
            summary.unreadable = states.count
            return summary
        }
        let plan = HistoryPlan.make(states: resolved, episodes: episodes, existing: existing)

        summary.matched = plan.matchedCount
        summary.notFound = plan.unmatchedCount
        for action in plan.actions {
            do {
                let observed = existing[action.episodeID]
                guard try await store.applyImportedHistory(action, expecting: observed) else { continue }
                switch action {
                case .markPlayed: summary.markedPlayed += 1
                case .saveProgress: summary.inProgress += 1
                }
            } catch {
                summary.failed += 1
            }
        }
        return summary
    }

    @concurrent
    private nonisolated static func feed(for podcast: JimmyKit.Podcast) async -> ParsedFeed? {
        let fetched = try? await FeedFetcher().fetch(from: podcast.feedURL, etag: nil, lastModified: nil)
        guard case .fetched(let data, _, _, _) = fetched else { return nil }
        return try? FeedParser.parse(data: data, podcastID: podcast.id, feedURL: podcast.feedURL)
    }
}
