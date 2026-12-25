import Foundation
import GRDB
import Testing
@testable import JimmyKit

/// Undo for episodes taken out of the queue: each returns to its place, whatever the queue did meanwhile.
struct QueueRestoreTests {
    /// A store with six queued episodes, `ids[0]` first.
    private func makeQueue() async throws -> (store: Store, ids: [UUID], podcast: Podcast) {
        let store = try Store(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-restore-\(UUID().uuidString).sqlite").path)
        let podcast = Podcast(title: "Show", cleanTitle: "Show", author: "Author",
                              feedURL: URL(string: "https://fixture.invalid/show.xml")!)
        let episodes = (0..<6).map { Episode(podcastID: podcast.id, title: "Episode \($0)") }
        try await store.restore(podcasts: [podcast], episodes: episodes, progress: [], bookmarks: [])
        for (index, episode) in episodes.enumerated() { try await store.enqueue(episode.id, at: index + 1) }
        return (store, episodes.map(\.id), podcast)
    }

    private func queue(_ store: Store) async throws -> [UUID] { try await store.queue().map(\.id) }

    @Test(arguments: [[0, 1], [4, 5], [0, 2, 5], [1, 2, 4], [0, 1, 2, 3, 4, 5], [3]])
    func anUnchangedQueueComesBackExactly(removed: [Int]) async throws {
        let (store, ids, _) = try await makeQueue()
        let removedIDs = removed.map { ids[$0] }
        try await store.dequeue(removedIDs)
        #expect(try await queue(store) == ids.filter { !removedIDs.contains($0) })

        let restored = try await store.restoreToQueue(Set(removedIDs), order: ids)

        #expect(restored == removedIDs)
        #expect(try await queue(store) == ids)
        let positions = try await store.pool.read { try Int.fetchAll($0, sql: "SELECT position FROM queue ORDER BY position") }
        #expect(positions == Array(1...6))
    }

    @Test func episodesAddedSinceStayAtTheEnd() async throws {
        let (store, ids, podcast) = try await makeQueue()
        try await store.dequeue([ids[1], ids[5]])
        let added = Episode(podcastID: podcast.id, title: "Added")
        try await store.addLocalEpisode(added, to: podcast)
        try await store.enqueue(added.id, at: 5)

        try await store.restoreToQueue([ids[1], ids[5]], order: ids)

        #expect(try await queue(store) == ids + [added.id])
    }

    @Test func theFirstEpisodeFinishingDoesNotShiftTheRest() async throws {
        let (store, ids, _) = try await makeQueue()
        try await store.dequeue([ids[2], ids[4]])
        try await store.dequeue(ids[0])

        try await store.restoreToQueue([ids[2], ids[4]], order: ids)

        #expect(try await queue(store) == Array(ids[1...]))
    }

    @Test func removedFirstEpisodesReturnBeforeTheNextOneStillQueued() async throws {
        let (store, ids, _) = try await makeQueue()
        try await store.dequeue([ids[0], ids[1]])
        // Playing the last episode moved it to the front.
        try await store.moveInQueue(ids[5], to: 1)

        try await store.restoreToQueue([ids[0], ids[1]], order: ids)

        #expect(try await queue(store) == [ids[5], ids[0], ids[1], ids[2], ids[3], ids[4]])
    }

    @Test func oneQueuedAgainByHandReturnsToItsOldPlace() async throws {
        let (store, ids, _) = try await makeQueue()
        try await store.dequeue([ids[0], ids[1]])
        try await store.enqueue(ids[1], at: 5)

        try await store.restoreToQueue([ids[0], ids[1]], order: ids)

        #expect(try await queue(store) == ids)
    }

    @Test func anEpisodeDeletedMeanwhileIsSkipped() async throws {
        let (store, ids, _) = try await makeQueue()
        try await store.dequeue([ids[1], ids[3]])
        try await store.pool.write { db in _ = try Episode.deleteOne(db, key: ids[1].uuidString) }

        #expect(try await store.restoreToQueue([ids[1], ids[3]], order: ids) == [ids[3]])

        #expect(try await queue(store) == [ids[0], ids[2], ids[3], ids[4], ids[5]])
    }

    @Test func anEpisodeOfAShowThatIsNotFollowedSurvivesClearAndUndo() async throws {
        let (store, ids, _) = try await makeQueue()
        let source = Podcast(title: "Not followed", cleanTitle: "Not followed", author: "",
                             feedURL: URL(string: "https://fixture.invalid/other.xml")!)
        let preview = Episode(title: "Kept", audioURL: URL(string: "https://fixture.invalid/kept.mp3"))
        guard case .appended(let kept) = try await store.appendPreviewEpisode(preview, from: source) else {
            Issue.record("Expected the preview to be queued")
            return
        }
        let order = try await queue(store)
        try await store.dequeue([ids[0], kept])

        try await store.restoreToQueue([ids[0], kept], order: order)

        #expect(try await queue(store) == ids + [kept])
        #expect(try await store.podcasts().map(\.title) == ["Show"])
    }
}
