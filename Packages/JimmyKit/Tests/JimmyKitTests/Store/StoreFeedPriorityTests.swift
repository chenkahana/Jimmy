import Foundation
import GRDB
import Testing
@testable import JimmyKit

struct StoreFeedPriorityTests {
    @Test func listeningAggregatesExcludeImportsAndPersistDispatchAcrossReopen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("store.sqlite").path
        let store = try Store(path: path)
        let url = URL(string: "https://priority.invalid/rss.xml")!
        let parsed = try FeedParser.parse(data: FeedFixtures.data("04_libsyn_style_basic.xml"),
                                          podcastID: FeedIDs.generatePodcastID(from: url), feedURL: url)
        let podcast = try await store.subscribe(feedURL: url, parsed: parsed)
        let episodes = try await store.episodes(podcastID: podcast.id)
        let now = Date()
        let tooOld = try #require(Calendar.current.date(byAdding: .day, value: -40, to: now))
        try await store.addListeningSeconds(1_200, podcastID: podcast.id, on: now)
        try await store.addListeningSeconds(3_600, podcastID: podcast.id, on: tooOld)
        try await store.addListeningSeconds(3_600, podcastID: nil, on: now)
        try await store.markPlayed(episodes[0].id)
        try await store.enqueue(episodes[1].id, at: 1)
        try await store.recordFeedDispatch([podcast.id], at: now)
        let noChange = FeedRefreshOutcome(podcastID: podcast.id, result: .success(.notModified))
        let saved = try await store.apply(noChange)
        #expect(saved.isEmpty)

        let reopened = try Store(path: path)
        let before = try await reopened.feedPrioritySnapshot(now: now)
        let evidence = try #require(before.evidence[podcast.id])
        #expect(evidence == FeedRefreshEvidence(queuedEpisodes: 1, recentListeningSeconds: 1_200, activeDays: 1))
        let dispatched = try #require(before.lastDispatch[podcast.id])
        #expect(abs(dispatched.timeIntervalSince(now)) < 1)
        let cached = FeedPriorityHintCache(generatedAt: now, evidence: [podcast.id: evidence])
        try await reopened.saveFeedPriorityHintCache(cached)
        let loaded = try await store.feedPrioritySnapshot(now: now)
        #expect(loaded.hintCache?.hints(matching: loaded.evidence, now: now) == [podcast.id])

        try await reopened.unsubscribe(podcast.id)
        try await reopened.recordFeedDispatch([podcast.id], at: now)
        let after = try await store.feedPrioritySnapshot(now: now)
        #expect(after.evidence[podcast.id] == nil)
        #expect(after.lastDispatch[podcast.id] == nil)
        #expect(after.hintCache?.hints(matching: after.evidence, now: now).isEmpty == true)
    }
}
