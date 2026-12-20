import XCTest
@testable import Jimmy

@MainActor
final class FeedRefreshGateTests: XCTestCase {
    func testLibraryPassCoversOverlappingLibraryAndShowRequests() async {
        let gate = FeedRefreshGate()
        let initial = await gate.claim(.library)
        XCTAssertTrue(initial)

        let second = Task { await gate.claim(.library) }
        let third = Task { await gate.claim(.show(UUID())) }
        await waitForWaiters(2, gate: gate)
        gate.finish(completed: true)
        let secondClaim = await second.value
        let thirdClaim = await third.value
        XCTAssertFalse(secondClaim)
        XCTAssertFalse(thirdClaim)
    }

    func testCanceledWaiterDoesNotCancelAnActivePass() async {
        let gate = FeedRefreshGate()
        let initial = await gate.claim(.library)
        XCTAssertTrue(initial)
        let cancelled = Task { await gate.claim(.show(UUID())) }
        await waitForWaiters(1, gate: gate)
        cancelled.cancel()
        let cancelledClaim = await cancelled.value
        XCTAssertFalse(cancelledClaim)

        let stillWaiting = Task { await gate.claim(.library) }
        await waitForWaiters(1, gate: gate)
        gate.finish(completed: true)
        let stillWaitingClaim = await stillWaiting.value
        XCTAssertFalse(stillWaitingClaim)
    }

    func testForegroundRequestCanTakeOverAfterAnInterruptedBackgroundPass() async {
        let gate = FeedRefreshGate()
        let initial = await gate.claim(.library)
        XCTAssertTrue(initial)
        let foreground = Task { await gate.claim(.library) }
        await waitForWaiters(1, gate: gate)
        gate.finish(completed: false)
        let foregroundClaim = await foreground.value
        XCTAssertTrue(foregroundClaim)
        gate.finish(completed: true)
    }

    private func waitForWaiters(_ count: Int, gate: FeedRefreshGate) async {
        let clock = ContinuousClock()
        let until = clock.now.advanced(by: .seconds(1))
        while gate.waitingCount < count, clock.now < until {
            try? await clock.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(gate.waitingCount, count)
    }
}
