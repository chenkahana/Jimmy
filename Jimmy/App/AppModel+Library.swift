import Foundation
import JimmyKit
import os

/// Library: the one place every screen subscribes, unsubscribes, and refreshes podcasts through.
/// `podcasts` (declared on `AppModel` itself) is kept current by `store.observePodcasts()`.
extension AppModel {
    /// Fetches, parses, and stores `feedURL` as a new subscription. Idempotent on feed URL: if
    /// already subscribed, returns the existing podcast rather than adding a duplicate.
    func subscribe(feedURL: URL) async throws -> JimmyKit.Podcast {
        guard let readyStore else { throw AppModelError.storeNotReady }

        let fetchableURL = FeedURLNormalizer.fetchableURL(for: feedURL)
        let fetchResult = try await feedFetcher.fetch(from: fetchableURL, etag: nil, lastModified: nil)

        let data: Data
        let etag: String?
        switch fetchResult {
        case .notModified:
            // Can't happen on a first fetch (no validators were sent), but a podcast with no
            // episodes yet is a better outcome than crashing on it.
            data = Data()
            etag = nil
        case .fetched(let fetchedData, let fetchedETag, _):
            data = fetchedData
            etag = fetchedETag
        }

        let podcastID = FeedIDs.generatePodcastID(from: fetchableURL)
        let parsed = try FeedParser.parse(data: data, podcastID: podcastID, feedURL: fetchableURL)
        return try await readyStore.subscribe(feedURL: fetchableURL, parsed: parsed, etag: etag)
    }

    /// Fetches and parses `feedURL` without saving anything — for a Discover search result's
    /// preview, shown before the user has subscribed.
    func previewPodcast(feedURL: URL) async throws -> (podcast: JimmyKit.Podcast, episodes: [JimmyKit.Episode]) {
        let fetchableURL = FeedURLNormalizer.fetchableURL(for: feedURL)
        let fetchResult = try await feedFetcher.fetch(from: fetchableURL, etag: nil, lastModified: nil)

        let data: Data
        switch fetchResult {
        case .notModified:
            data = Data()
        case .fetched(let fetchedData, _, _):
            data = fetchedData
        }

        let podcastID = FeedIDs.generatePodcastID(from: fetchableURL)
        let parsed = try FeedParser.parse(data: data, podcastID: podcastID, feedURL: fetchableURL)
        let title = parsed.podcast.title ?? fetchableURL.absoluteString
        let podcast = JimmyKit.Podcast(
            id: podcastID,
            title: title,
            cleanTitle: title,
            author: parsed.podcast.author ?? "",
            description: parsed.podcast.description ?? "",
            feedURL: fetchableURL,
            artworkURL: parsed.podcast.artworkURL,
            lastEpisodeDate: parsed.episodes.compactMap(\.publishedDate).max()
        )
        return (podcast, parsed.episodes)
    }

    /// Sets whether `podcastID`'s newly-fetched episodes are auto-added to the queue.
    func setAutoAddToQueue(_ enabled: Bool, podcastID: UUID) async {
        try? await readyStore?.setAutoAddToQueue(enabled, podcastID: podcastID)
    }

    /// Append from already-loaded preview data. A success result is emitted only after the
    /// single database transaction commits, and neither Follow nor playback runs here.
    func appendPreviewEpisode(_ episode: JimmyKit.Episode, from podcast: Jimmy.Podcast) async throws -> PreviewQueueResult {
        guard let readyStore else { throw AppModelError.storeNotReady }
        let source = JimmyKit.Podcast(
            id: podcast.id, title: podcast.title, cleanTitle: podcast.cleanTitle,
            author: podcast.author, description: podcast.description, feedURL: podcast.feedURL,
            artworkURL: podcast.artworkURL
        )
        return try await readyStore.appendPreviewEpisode(episode, from: source)
    }

    /// Remove subscription-only episodes while keeping explicitly retained Queue references.
    func unsubscribe(_ podcastID: UUID) async {
        try? await readyStore?.unsubscribe(podcastID)
    }

    /// Refreshes every subscribed podcast's feed, applies each outcome to the store, and
    /// auto-adds newly-fetched episodes to the queue for podcasts with `autoAddToQueue` set —
    /// capped at 5 episodes per refresh, matching today's background refresh.
    func refreshAll() async {
        guard let readyStore else { return }
        let subscribedPodcasts: [JimmyKit.Podcast]
        do {
            // Cold app launches and background task launches can run before the first
            // observable `podcasts` snapshot. Use the saved subscriptions for the refresh.
            subscribedPodcasts = try await readyStore.subscriptionsForRefresh()
        } catch {
            Logger(subsystem: "com.chenkahana.Jimmy", category: "FeedRefresh")
                .error("Could not read subscriptions for refresh: \(error.localizedDescription)")
            return
        }
        guard !subscribedPodcasts.isEmpty else {
            lastRefreshErrors = [:]
            return
        }

        let requests = subscribedPodcasts.map {
            FeedRefreshRequest(podcastID: $0.id, feedURL: $0.feedURL, etag: $0.etag)
        }
        let outcomes = await FeedRefresher.refresh(requests, fetcher: feedFetcher)
        let autoAddPodcastIDs = Set(subscribedPodcasts.filter(\.autoAddToQueue).map(\.id))

        var errors: [UUID: String] = [:]
        var autoAddedCount = 0
        for outcome in outcomes {
            await apply(outcome, readyStore: readyStore, autoAddPodcastIDs: autoAddPodcastIDs, autoAddedCount: &autoAddedCount, errors: &errors)
        }
        lastRefreshErrors = errors
    }

    /// Refreshes one podcast's feed and applies the outcome, same as one feed out of
    /// `refreshAll()`.
    func refresh(_ podcastID: UUID) async {
        guard let readyStore else { return }
        guard let podcast = podcasts.first(where: { $0.id == podcastID }) else { return }

        let request = FeedRefreshRequest(podcastID: podcast.id, feedURL: podcast.feedURL, etag: podcast.etag)
        guard let outcome = await FeedRefresher.refresh([request], fetcher: feedFetcher).first else { return }

        let autoAddPodcastIDs: Set<UUID> = podcast.autoAddToQueue ? [podcastID] : []
        var errors = lastRefreshErrors
        var autoAddedCount = 0
        await apply(outcome, readyStore: readyStore, autoAddPodcastIDs: autoAddPodcastIDs, autoAddedCount: &autoAddedCount, errors: &errors)
        lastRefreshErrors = errors
    }

    private func apply(
        _ outcome: FeedRefreshOutcome,
        readyStore: Store,
        autoAddPodcastIDs: Set<UUID>,
        autoAddedCount: inout Int,
        errors: inout [UUID: String]
    ) async {
        switch outcome.result {
        case .failure(let error):
            errors[outcome.podcastID] = String(describing: error)
        case .success:
            let newEpisodeIDs: [UUID]
            do {
                newEpisodeIDs = try await readyStore.apply(outcome)
                errors[outcome.podcastID] = nil
            } catch {
                errors[outcome.podcastID] = String(describing: error)
                return
            }
            guard autoAddPodcastIDs.contains(outcome.podcastID) else { return }
            let maxAutoAddPerRefresh = 5
            for episodeID in newEpisodeIDs {
                guard autoAddedCount < maxAutoAddPerRefresh else { return }
                guard !isQueued(episodeID) else { continue }
                await enqueue(episodeID)
                autoAddedCount += 1
            }
        }
    }
}

enum AppModelError: Error {
    case storeNotReady
}
