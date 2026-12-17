import Foundation
import JimmyKit

/// The artwork and rows from one Queue observation. Reordering changes only the row order.
@MainActor
struct QueueArtworkSnapshot {
    private nonisolated struct Identity: Hashable {
        let episode: UUID
        let owner: UUID
    }

    var episodes: [Episode]
    private let ownerArtwork: [Identity: URL]

    init(_ items: [EpisodeListItem] = []) {
        episodes = items.map { $0.asLegacyEpisode() }
        ownerArtwork = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (Identity, URL)? in
            guard let owner = item.episode.podcastID, let url = item.queueOwnerArtworkURL else { return nil }
            return (Identity(episode: item.id, owner: owner), url)
        })
    }

    func artwork(for episode: Episode) -> URL? {
        guard let owner = episode.podcastID else { return nil }
        return ownerArtwork[Identity(episode: episode.id, owner: owner)]
    }

    func ghost(_ id: UUID) -> Episode? {
        episodes.first { $0.id == id }
    }
}

@MainActor
struct QueueArtworkPresentation {
    var shown = QueueArtworkSnapshot()
    private var held: QueueArtworkSnapshot?

    mutating func receive(_ snapshot: QueueArtworkSnapshot, whileDragging: Bool) {
        if whileDragging {
            held = snapshot
        } else {
            shown = snapshot
            held = nil
        }
    }

    // A press can be cancelled before any row lifts; QueueReorder has no onLand for that path.
    mutating func releaseHeldWithoutDrop() {
        guard let held else { return }
        shown = held
        self.held = nil
    }

    /// Adopt the last accepted observation and return the same store anchors as the visual drop.
    /// A removed row stays removed. A non-move/cancel simply publishes the latest snapshot.
    mutating func land(_ episodeID: UUID, moved: Bool) -> [UUID]? {
        var latest = held ?? shown
        held = nil
        guard moved, let dragged = latest.ghost(episodeID) else {
            shown = latest
            return nil
        }
        let rowsAbove = shown.episodes.prefix { $0.id != episodeID }.reversed().map(\.id)
        var order = latest.episodes.filter { $0.id != episodeID }
        let above = rowsAbove.lazy.compactMap { id in order.firstIndex { $0.id == id } }.first
        order.insert(dragged, at: above.map { $0 + 1 } ?? 0)
        latest.episodes = order
        shown = latest
        return rowsAbove
    }
}
