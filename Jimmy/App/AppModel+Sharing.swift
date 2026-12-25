import Foundation
import JimmyKit

/// The show or episode someone asked to share. An episode opened from a preview carries its show,
/// since neither is saved.
enum ShareTarget {
    case show(Jimmy.Podcast)
    case episode(JimmyKit.Episode, show: Jimmy.Podcast? = nil)

    var isEpisode: Bool {
        if case .episode = self { true } else { false }
    }
}

struct ShareOutcome {
    let resolution: ShareResolution
    /// The item is saved, so a Spotify link can be saved with it.
    var isStored = false
    /// The item is public and its Apple Podcasts link isn't known, so it could be looked up.
    var canFindOnApple = false
}

/// Sharing: one link for a show or episode at the chosen source, from what's saved first.
extension AppModel {
    private static let shareTimeout: Duration = .seconds(20)

    /// `source` is the only place looked in; the caller offers the alternatives, if any, as a choice.
    func shareLink(for target: ShareTarget, source: ShareSource) async -> ShareOutcome {
        let work = Task { await findShareLink(for: target, source: source) }
        let limit = Task {
            try await Task.sleep(for: Self.shareTimeout)
            work.cancel()
        }
        defer { limit.cancel() }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    /// Saves a Spotify link the listener added. False if it isn't a link to a show (or an episode, for an episode).
    func saveSpotifyLink(_ url: URL, for target: ShareTarget) async -> Bool {
        guard let readyStore else { return false }
        return switch target {
        case .show(let show): (try? await readyStore.saveSpotifyURL(url, podcastID: show.id)) ?? false
        case .episode(let episode, _): (try? await readyStore.saveSpotifyURL(url, episodeID: episode.id)) ?? false
        }
    }

    private func findShareLink(for target: ShareTarget, source: ShareSource) async -> ShareOutcome {
        guard let readyStore else { return ShareOutcome(resolution: .unavailable(.feedUnreachable, alternatives: [])) }
        let show: Jimmy.Podcast
        var episode: JimmyKit.Episode?
        switch target {
        case .show(let podcast):
            show = podcast
        case .episode(let item, let podcast):
            episode = item
            var owner = podcast
            if owner == nil, let id = item.podcastID { owner = try? await readyStore.podcast(id: id)?.asLegacyPodcast() }
            guard let owner else { return ShareOutcome(resolution: .unavailable(.notPublic, alternatives: [])) }
            show = owner
        }

        let isShowStored = await isStored(show.id, in: readyStore)
        var isEpisodeStored = false
        if let episode, isShowStored {
            // An episode of another show can have the same id, so check whose it is.
            isEpisodeStored = (try? await readyStore.episode(id: episode.id))??.podcastID == show.id
        }
        var showLinks = isShowStored ? try? await readyStore.shareLinks(podcastID: show.id) : nil
        var episodeLinks: EpisodeShareLinks?
        if let episode, isEpisodeStored { episodeLinks = try? await readyStore.shareLinks(episodeID: episode.id) }

        var item = ShareItem(showTitle: show.title, feedURL: show.feedURL, showLinks: showLinks ?? ShowShareLinks())
        // Followed before links were stored, queued from a preview, or only a preview: read the feed once.
        if showLinks == nil || (episode != nil && episodeLinks == nil), item.publicFeedURL != nil {
            if let parsed = await parsedFeed(at: show.feedURL, podcastID: show.id) {
                if isShowStored {
                    try? await readyStore.saveShareLinks(
                        from: parsed, podcastID: show.id, requestedEpisodeID: isEpisodeStored ? episode?.id : nil
                    )
                    showLinks = try? await readyStore.shareLinks(podcastID: show.id)
                }
                if let episode, isEpisodeStored { episodeLinks = try? await readyStore.shareLinks(episodeID: episode.id) }
                showLinks = showLinks ?? ShowShareLinks(
                    siteURL: parsed.podcast.siteURL, movedFeedURL: parsed.podcast.newFeedURL, isUnlisted: parsed.podcast.isUnlisted
                )
                if let episode, episodeLinks == nil { episodeLinks = parsed.links[episode.id] }
            } else if showLinks == nil {
                // The feed may ask not to be listed, so nothing about it is shared unread.
                return ShareOutcome(resolution: .unavailable(.feedUnreachable, alternatives: []))
            }
        }
        item.showLinks = showLinks ?? ShowShareLinks()
        item.episode = episode.map { ShareItem.EpisodeItem(episode: $0, links: episodeLinks ?? EpisodeShareLinks()) }

        let result = await shareLinkResolver.resolve(item, source: source)
        if let appleID = result.appleID, isShowStored { try? await readyStore.saveAppleID(appleID, podcastID: show.id) }
        if let url = result.appleEpisodeURL, let episode, isEpisodeStored {
            try? await readyStore.saveAppleURL(url, episodeID: episode.id)
        }
        let knowsAppleLink = item.episode.map { $0.links.appleURL != nil } ?? (item.showLinks.appleID != nil)
        return ShareOutcome(
            resolution: result.resolution,
            isStored: episode == nil ? isShowStored : isEpisodeStored,
            canFindOnApple: source != .applePodcasts && item.publicFeedURL != nil && !knowsAppleLink
        )
    }

    private func isStored(_ podcastID: UUID, in store: Store) async -> Bool {
        (try? await store.podcast(id: podcastID)) != nil
    }

    private func parsedFeed(at feedURL: URL, podcastID: UUID) async -> ParsedFeed? {
        let url = FeedURLNormalizer.fetchableURL(for: feedURL)
        guard case .fetched(let data, _, _, _)? = try? await feedFetcher.fetch(from: url, etag: nil, lastModified: nil) else {
            return nil
        }
        let parsed = try? await Task.detached { try FeedParser.parse(data: data, podcastID: podcastID, feedURL: url) }.value
        // The part that is missing could be the publisher's request not to be listed.
        return parsed?.isPartial == true ? nil : parsed
    }
}
