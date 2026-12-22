import Foundation

/// Read access to the play queue that `Playback` needs for auto-advance. Backed by the
/// (parallel-authored) Store module in the real app; kept as a protocol so `Playback` doesn't
/// depend on that work directly.
public protocol QueueSource {
    /// The episode that should play after `episodeID` (the currently/just-finished episode),
    /// or `nil` if the queue is empty.
    func episode(after episodeID: UUID?) async -> Episode?

    /// The remaining Queue in playback order. The store reads it in one snapshot so an absent
    /// enclosure doesn't require a database read for every entry.
    func upcomingEpisodes(after episodeID: UUID?) async -> [Episode]

    /// Remove a finished episode from the queue.
    func removeFinished(_ episodeID: UUID) async
}

public extension QueueSource {
    func upcomingEpisodes(after episodeID: UUID?) async -> [Episode] {
        var upcoming: [Episode] = []
        var seen = Set(episodeID.map { [$0] } ?? [])
        var cursor = episodeID
        while let next = await episode(after: cursor), seen.insert(next.id).inserted {
            upcoming.append(next)
            cursor = next.id
        }
        return upcoming
    }
}
