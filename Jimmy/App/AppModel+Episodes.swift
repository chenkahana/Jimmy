import Foundation
import GRDB
import JimmyKit

/// Podcast detail, episode rows, and episode detail: the one place these screens read episodes
/// (joined with progress/queue/download state), mark played/unplayed, and read/write bookmarks,
/// transcripts, and chapters — all through `Store` directly.
extension AppModel {
    /// One-shot fetch of `episodeID`'s current `JimmyKit.Episode`, or `nil` if it doesn't exist
    /// (e.g. deleted since a cached navigation target was captured) or the store isn't ready.
    func episode(id episodeID: UUID) async -> JimmyKit.Episode? {
        guard let readyStore else { return nil }
        return try? await readyStore.episode(id: episodeID)
    }

    func progress(for episodeID: UUID) async -> JimmyKit.Progress? {
        guard let readyStore else { return nil }
        return try? await readyStore.progress(for: episodeID)
    }

    /// An async sequence of `podcastID`'s episodes — or, with `podcastID` nil, every episode
    /// across the whole library — each joined with progress, queue membership, and download
    /// state. `nil` while the store isn't ready.
    func observeEpisodes(podcastID: UUID?) -> AsyncValueObservation<[JimmyKit.EpisodeListItem]>? {
        readyStore?.observeEpisodes(podcastID: podcastID)
    }

    func observeQueueItems() -> AsyncValueObservation<[JimmyKit.EpisodeListItem]>? {
        readyStore?.observeQueueItems()
    }

    /// Marks `episodeID` played/unplayed. Position is left untouched, matching today's "mark
    /// played" toggle.
    func markPlayed(_ episodeID: UUID) async {
        try? await readyStore?.markPlayed(episodeID)
    }

    func markUnplayed(_ episodeID: UUID) async {
        try? await readyStore?.markUnplayed(episodeID)
    }

    // MARK: - Bookmarks

    func bookmarks(for episodeID: UUID) async -> [JimmyKit.Bookmark] {
        (try? await readyStore?.bookmarks(for: episodeID)) ?? []
    }

    @discardableResult
    func addBookmark(episodeID: UUID, timestamp: TimeInterval, note: String = "") async -> JimmyKit.Bookmark? {
        try? await readyStore?.addBookmark(episodeID: episodeID, timestamp: timestamp, note: note)
    }

    func deleteBookmark(_ id: UUID) async {
        try? await readyStore?.deleteBookmark(id)
    }

    // MARK: - Transcript and chapters

    func transcript(for episodeID: UUID) async -> JimmyKit.Transcript? {
        guard let store = readyStore else { return nil }
        do {
            if let source = try await store.feedExtras(for: episodeID)?.transcript {
                if source.segments != nil { return source }
                let resolved = try await FeedExtrasLoader().transcript(source)
                if try await store.cacheFeedTranscript(resolved) { return resolved }
                return try await store.feedExtras(for: episodeID)?.transcript
            }
        } catch { /* Keep readable legacy data available; retry the network on the next open. */ }
        return try? await store.transcript(for: episodeID)
    }

    // Legacy rows remain supported when writing outside the feed-backed cache.
    func saveTranscript(_ transcript: JimmyKit.Transcript) async {
        try? await readyStore?.saveTranscript(transcript)
    }

    func chapters(for episodeID: UUID) async -> [JimmyKit.Chapter] {
        guard let store = readyStore else { return [] }
        do {
            if let extras = try await store.feedExtras(for: episodeID), let url = extras.chaptersURL {
                if let chapters = extras.chapters { return chapters }
                let chapters = try await FeedExtrasLoader().chapters(from: url)
                if try await store.cacheFeedChapters(chapters, for: episodeID, from: url) { return chapters }
                return try await store.feedExtras(for: episodeID)?.chapters ?? []
            }
        } catch { /* Keep readable legacy data available; retry the network on the next open. */ }
        return (try? await store.chapters(for: episodeID)) ?? []
    }

    func saveChapters(_ chapters: [JimmyKit.Chapter], for episodeID: UUID) async {
        try? await readyStore?.saveChapters(chapters, for: episodeID)
    }
}
