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

        // A followed show may have moved since `feedURL` was published, and the old address may be gone.
        let address = FeedURLNormalizer.fetchableURL(for: feedURL)
        let currentURL = try await readyStore.currentFeedURL(for: address)
        let feed: ReadFeed
        do {
            feed = try await readFeed(at: currentURL)
        } catch {
            // Or the new address is gone and the old one works again. The next refresh moves the show back.
            guard currentURL != address, let old = try? await readFeed(at: address),
                  try await readyStore.sharesEpisode(old.parsed, withShowAt: address) else { throw error }
            return try await readyStore.subscribe(feedURL: address, parsed: old.parsed)
        }
        return try await readyStore.subscribe(feedURL: currentURL, parsed: feed.parsed, etag: feed.etag,
                                              lastModified: feed.lastModified, fingerprint: feed.fingerprint)
    }

    private struct ReadFeed {
        let parsed: ParsedFeed
        let etag: String?
        let lastModified: String?
        let fingerprint: String
    }

    private func readFeed(at url: URL) async throws -> ReadFeed {
        // With no validators sent, a server has nothing to answer "not modified" to. An empty document is
        // then reported as a broken feed.
        var data = Data(), etag: String?, lastModified: String?
        if case .fetched(let body, let newETag, let newLastModified, _) =
            try await feedFetcher.fetch(from: url, etag: nil, lastModified: nil) {
            (data, etag, lastModified) = (body, newETag, newLastModified)
        }
        let parsed = try FeedParser.parse(data: data, podcastID: FeedIDs.generatePodcastID(from: url), feedURL: url)
        return ReadFeed(parsed: parsed, etag: etag, lastModified: lastModified, fingerprint: FeedParser.fingerprint(of: data))
    }

    /// Fetches and parses `feedURL` without saving anything — for a Discover search result's
    /// preview, shown before the user has subscribed.
    func previewPodcast(feedURL: URL) async throws -> (podcast: JimmyKit.Podcast, episodes: [JimmyKit.Episode]) {
        let fetchableURL = FeedURLNormalizer.fetchableURL(for: feedURL)
        let parsed = try await readFeed(at: fetchableURL).parsed
        let podcastID = FeedIDs.generatePodcastID(from: fetchableURL)
        previewGUIDs[podcastID] = parsed.uniqueGUIDs
        let title = parsed.podcast.title ?? fetchableURL.absoluteString
        let podcast = JimmyKit.Podcast(
            id: podcastID,
            title: title,
            cleanTitle: title,
            author: parsed.podcast.author ?? "",
            description: parsed.podcast.description ?? "",
            feedURL: fetchableURL,
            artworkURL: parsed.podcast.artworkURL,
            lastEpisodeDate: parsed.latestEpisodeDate()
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
        return try await readyStore.appendPreviewEpisode(episode, from: source, guid: previewGUIDs[podcast.id]?[episode.id])
    }

    /// Remove subscription-only episodes and their downloads while keeping explicitly retained
    /// Queue references.
    func unsubscribe(_ podcastID: UUID) async {
        guard let deletedIDs = try? await readyStore?.unsubscribe(podcastID) else { return }
        await downloads?.removeDownloads(ofDeletedEpisodes: deletedIDs, playing: playback?.currentEpisode?.id)
    }

    /// Refresh all followed shows. A second trigger joins the same pass instead of
    /// starting more requests. The completed feeds are saved before the rest finish.
    @discardableResult
    func refreshAll() async -> Bool {
        await runFeedRefresh(.library)
    }

    /// Refresh one show, or join an in-flight pass that already includes it.
    func refresh(_ podcastID: UUID) async {
        _ = await runFeedRefresh(.show(podcastID))
    }

    private func runFeedRefresh(_ scope: FeedRefreshGate.Scope) async -> Bool {
        guard await feedRefreshGate.claim(scope) else { return !Task.isCancelled }
        var completed = false
        defer { feedRefreshGate.finish(completed: completed) }
        guard let readyStore else { return false }

        let subscribedPodcasts: [JimmyKit.Podcast]
        do {
            // A cold foreground or background launch may run before UI observations start.
            let saved = try await readyStore.subscriptionsForRefresh()
            switch scope {
            case .library: subscribedPodcasts = saved
            case .show(let id): subscribedPodcasts = saved.filter { $0.id == id }
            }
        } catch {
            Logger(subsystem: "com.chenkahana.Jimmy", category: "FeedRefresh")
                .error("Could not read subscriptions for refresh: \(error.localizedDescription)")
            return false
        }
        guard !Task.isCancelled else { return false }

        let fetchable = subscribedPodcasts.filter { ["http", "https"].contains($0.feedURL.scheme?.lowercased() ?? "") }
        let ordered: [JimmyKit.Podcast]
        if scope == .library, fetchable.count > 1 {
            // This reads local aggregates and an already-produced hint snapshot. It never calls a model.
            let facts = try? await readyStore.feedPrioritySnapshot()
            let playingID = playback.flatMap { $0.isPlaying && !$0.isStandalone ? $0.currentEpisode?.podcastID : nil }
            let byID = Dictionary(uniqueKeysWithValues: fetchable.map { ($0.id, $0) })
            let candidates = fetchable.map { podcast in
                FeedRefreshCandidate(id: podcast.id, lastAttempt: facts?.lastDispatch[podcast.id] ?? podcast.lastFetched,
                                     isPlaying: podcast.id == playingID, autoAddsToQueue: podcast.autoAddToQueue,
                                     evidence: facts?.evidence[podcast.id] ?? .init())
            }
            let hints = facts?.hintCache?.hints(matching: facts?.evidence ?? [:]) ?? []
            ordered = FeedRefreshCandidate.order(candidates, hintedIDs: hints).compactMap { byID[$0] }
        } else {
            ordered = fetchable
        }
        guard !Task.isCancelled else { return false }
        let requests: [FeedRefreshRequest]
        do {
            requests = try await readyStore.feedRefreshRequests(for: ordered)
        } catch {
            Logger(subsystem: "com.chenkahana.Jimmy", category: "FeedRefresh")
                .error("Could not read feed state for refresh: \(error.localizedDescription)")
            return false
        }
        let queueEnabled = Set(ordered.filter(\.autoAddToQueue).map(\.id))
        var errors: [UUID: String] = scope == .library ? [:] : lastRefreshErrors
        var autoAddedCount = 0
        for await event in FeedRefresher.events(requests, fetcher: feedFetcher) {
            guard !Task.isCancelled else { return false }
            switch event {
            case .dispatched(let ids):
                // A ledger error never cancels network work or prevents saving a response.
                try? await readyStore.recordFeedDispatch(ids)
            case .outcome(let outcome):
                await apply(outcome, readyStore: readyStore, autoAddPodcastIDs: queueEnabled,
                            autoAddedCount: &autoAddedCount, errors: &errors)
            }
        }
        guard !Task.isCancelled else { return false }
        lastRefreshErrors = errors
        completed = true
        await cloudSync.feedsWereRefreshed()
        return true
    }

    /// The episodes whose ID the player, the next launch or an open page still uses.
    private var openEpisodeIDs: Set<UUID> {
        let lastPlayed = UserDefaults.standard.string(forKey: PrivateHPRPreview.lastEpisodeKey).flatMap(UUID.init(uuidString:))
        return Set([playback?.currentEpisode?.id, lastPlayed].compactMap { $0 } + openEpisodePages.allObjects.map(\.episode.id))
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
                newEpisodeIDs = try await readyStore.apply(outcome, openEpisodeIDs: openEpisodeIDs)
                errors[outcome.podcastID] = nil
            } catch {
                errors[outcome.podcastID] = String(describing: error)
                return
            }
            guard autoAddPodcastIDs.contains(outcome.podcastID) else { return }
            let maxAutoAddPerRefresh = 5
            // Played or removed on another device before this one had them.
            let done = cloudSync.isOn ? (try? await readyStore.episodesDoneElsewhere(newEpisodeIDs)) ?? [] : []
            for episodeID in newEpisodeIDs {
                guard autoAddedCount < maxAutoAddPerRefresh else { return }
                guard !isQueued(episodeID), !done.contains(episodeID) else { continue }
                try? await readyStore.enqueueAutomatically(episodeID)
                NotificationCenter.default.post(name: .episodeAddedToQueue, object: episodeID)
                autoAddedCount += 1
            }
        }
    }
}

enum AppModelError: Error {
    case storeNotReady
}
