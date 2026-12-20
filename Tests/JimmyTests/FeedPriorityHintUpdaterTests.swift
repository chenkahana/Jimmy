import Foundation
import XCTest
import JimmyKit
@testable import Jimmy

@MainActor
final class FeedPriorityHintUpdaterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10_000)
    private let a = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let b = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!

    private var evidence: [UUID: FeedRefreshEvidence] {
        [a: .init(queuedEpisodes: 1), b: .init(recentListeningSeconds: 600)]
    }

    func testUnavailableModelNeverRunsAndClearsCachedHints() async {
        let updater = FeedPriorityHintUpdater()
        let expired = FeedPriorityHintCache(generatedAt: now.addingTimeInterval(-FeedPriorityHintCache.expiration),
                                            evidence: evidence)
        var clearCount = 0
        await updater.updateIfDue(now: now,
                                  load: { .init(evidence: self.evidence, hintCache: expired) },
                                  save: { cache in XCTAssertNil(cache); clearCount += 1 },
                                  isAvailable: { false }, infer: { _ in
            XCTFail("Unavailable model must never be called")
            return []
        })
        XCTAssertEqual(clearCount, 1)
    }

    func testThreeDayCadenceAndInvalidOutputDoNotReplaceSnapshot() async {
        let updater = FeedPriorityHintUpdater()
        let original = FeedPriorityHintCache(generatedAt: now, evidence: evidence)
        let until = now.addingTimeInterval(FeedPriorityHintCache.updateInterval - 1)
        var inferenceCount = 0
        await updater.updateIfDue(now: until, load: { .init(evidence: self.evidence, hintCache: original) },
                                  save: { _ in XCTFail("Cache should remain unchanged") },
                                  isAvailable: { true }, infer: { _ in inferenceCount += 1; return [0] })
        XCTAssertEqual(inferenceCount, 0)
        await updater.updateIfDue(now: until.addingTimeInterval(1),
                                  load: { .init(evidence: self.evidence, hintCache: original) },
                                  save: { _ in XCTFail("Invalid output must not replace the cache") },
                                  isAvailable: { true }, infer: { prompt in
            XCTAssertFalse(prompt.contains(self.a.uuidString))
            XCTAssertFalse(prompt.contains(self.b.uuidString))
            inferenceCount += 1
            return [0, 99]
        })
        XCTAssertEqual(inferenceCount, 1)
    }

    func testConcurrentUpdateCoalescesAndCancellationDoesNotCommit() async throws {
        let updater = FeedPriorityHintUpdater()
        let gate = HintTestGate()
        let snapshot = Store.FeedPrioritySnapshot(evidence: evidence)
        var saves = 0
        let first = Task { @MainActor in
            await updater.updateIfDue(now: self.now, load: { snapshot }, save: { _ in saves += 1 },
                                      isAvailable: { true }, infer: { _ in await gate.hold(); return [0] })
        }
        defer { gate.release() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !gate.started, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(gate.started)
        await updater.updateIfDue(now: now, load: { XCTFail("A concurrent update should exit before loading"); return snapshot },
                                  save: { _ in saves += 1 }, isAvailable: { true }, infer: { _ in [1] })
        first.cancel()
        gate.release()
        await first.value
        XCTAssertEqual(saves, 0)
    }
}

@MainActor
final class HintTestGate {
    private(set) var started = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    func hold() async {
        started = true
        guard !released else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        released = true
        let continuation = waiter
        waiter = nil
        continuation?.resume()
    }
}
