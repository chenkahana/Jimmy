import XCTest
import Foundation
import JimmyKit
@testable import Jimmy

@MainActor
final class QueueArtworkSnapshotTests: XCTestCase {
    private let oldCover = URL(string: "https://fixture.invalid/old.png")!
    private let newCover = URL(string: "https://fixture.invalid/new.png")!

    func testHeldRowAndGhostKeepOldOwnerAcrossRestoreUntilLanding() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(path: root.appendingPathComponent("queue.sqlite").path)
        let oldOwner = owner("old", art: oldCover)
        let newOwner = owner("new", art: newCover)
        let original = JimmyKit.Episode(podcastID: oldOwner.id, title: "Original")
        let neighbor = JimmyKit.Episode(podcastID: oldOwner.id, title: "Neighbor")
        try await store.restore(podcasts: [oldOwner, newOwner], episodes: [original, neighbor],
                                progress: [], bookmarks: [])
        try await store.enqueue(original.id, at: 1)
        try await store.enqueue(neighbor.id, at: 2)
        let initialFollows = try await store.podcasts().map(\.id)
        var values = store.observeQueueItems().makeAsyncIterator()
        let initial = try await values.next()
        var presentation = QueueArtworkPresentation()
        presentation.receive(QueueArtworkSnapshot(try XCTUnwrap(initial)), whileDragging: false)
        // The production gesture locally moves the visual slot; the persisted queue is unchanged.
        presentation.shown.episodes.swapAt(0, 1)

        let replacement = JimmyKit.Episode(id: original.id, podcastID: newOwner.id, title: "Reassigned")
        try await store.restore(podcasts: [], episodes: [replacement], progress: [], bookmarks: [])
        let updated = try await values.next()
        let newSnapshot = QueueArtworkSnapshot(try XCTUnwrap(updated))
        presentation.receive(newSnapshot, whileDragging: true)

        let heldRow = try XCTUnwrap(presentation.shown.episodes.last)
        let heldGhost = try XCTUnwrap(presentation.shown.ghost(original.id))
        XCTAssertEqual(heldRow.podcastID, oldOwner.id)
        XCTAssertEqual(heldGhost.podcastID, oldOwner.id)
        XCTAssertEqual(presentation.shown.artwork(for: heldRow), oldCover)
        XCTAssertEqual(presentation.shown.artwork(for: heldGhost), oldCover)
        XCTAssertNil(newSnapshot.artwork(for: heldGhost), "The episode UUID alone cannot authorize new-owner cover art")

        XCTAssertEqual(presentation.land(original.id, moved: true), [neighbor.id])
        let landed = try XCTUnwrap(presentation.shown.ghost(original.id))
        XCTAssertEqual(presentation.shown.episodes.map(\.id), [neighbor.id, original.id])
        XCTAssertEqual(landed.podcastID, newOwner.id)
        XCTAssertEqual(presentation.shown.artwork(for: landed), newCover)
        XCTAssertNil(presentation.shown.artwork(for: heldRow))
        let stillFollowed = try await store.podcasts().map(\.id)
        let storedOrder = try await store.queue().map(\.id)
        let progress = try await store.progress(for: original.id)
        XCTAssertEqual(stillFollowed, initialFollows)
        XCTAssertEqual(storedOrder, [original.id, neighbor.id], "Cover resolution must not persist a reorder")
        XCTAssertNil(progress)
    }

    func testRemovalAndCancelledPressHoldOldArtUntilSnapshotIsReleased() throws {
        let oldOwner = owner("old", art: oldCover)
        let newOwner = owner("new", art: newCover)
        let old = JimmyKit.Episode(podcastID: oldOwner.id, title: "Held")
        let replacement = JimmyKit.Episode(id: old.id, podcastID: newOwner.id, title: "Reassigned")
        let initial = QueueArtworkSnapshot([.init(episode: old, queueOwnerArtworkURL: oldCover)])
        let changed = QueueArtworkSnapshot([.init(episode: replacement, queueOwnerArtworkURL: newCover)])
        var presentation = QueueArtworkPresentation()
        presentation.receive(initial, whileDragging: false)
        presentation.receive(changed, whileDragging: true)
        XCTAssertEqual(presentation.shown.artwork(for: try XCTUnwrap(presentation.shown.ghost(old.id))), oldCover)
        presentation.releaseHeldWithoutDrop()
        XCTAssertEqual(presentation.shown.artwork(for: try XCTUnwrap(presentation.shown.ghost(old.id))), newCover)

        presentation.receive(initial, whileDragging: false)
        presentation.receive(QueueArtworkSnapshot(), whileDragging: true)
        XCTAssertEqual(presentation.shown.artwork(for: try XCTUnwrap(presentation.shown.ghost(old.id))), oldCover)
        XCTAssertNil(presentation.land(old.id, moved: true), "A removed row must not produce a store move")
        XCTAssertNil(presentation.shown.ghost(old.id))

        presentation.receive(initial, whileDragging: false)
        presentation.receive(changed, whileDragging: true)
        XCTAssertNil(presentation.land(old.id, moved: false))
        XCTAssertEqual(presentation.shown.artwork(for: try XCTUnwrap(presentation.shown.ghost(old.id))), newCover)
    }

    private func owner(_ title: String, art: URL) -> JimmyKit.Podcast {
        JimmyKit.Podcast(title: title, cleanTitle: title, author: "Fixture",
                feedURL: URL(string: "https://fixture.invalid/\(title).xml")!, artworkURL: art)
    }
}
