import XCTest
@testable import Jimmy

@MainActor
final class BackgroundSchedulerPolicyTests: XCTestCase {
    func testBothPendingRequestsArePreserved() async {
        let manager = BackgroundTaskManager.shared
        var submitted: [String] = []
        await manager.scheduleMissingRequests(
            pendingIdentifiers: { Set(BackgroundTaskManager.Kind.allCases.map(\.identifier)) },
            submit: { submitted.append($0.identifier) }
        )
        XCTAssertTrue(submitted.isEmpty)
        print("BACKGROUND_SCHEDULER_POLICY both_pending_submit_count=\(submitted.count)")
    }

    func testOnlyTheMissingRequestIsSubmitted() async {
        let manager = BackgroundTaskManager.shared
        var submitted: [String] = []
        await manager.scheduleMissingRequests(
            pendingIdentifiers: { [BackgroundTaskManager.Kind.refresh.identifier] },
            submit: { submitted.append($0.identifier) }
        )
        XCTAssertEqual(submitted, [BackgroundTaskManager.Kind.processing.identifier])
        print("BACKGROUND_SCHEDULER_POLICY one_missing_submit_count=\(submitted.count)")
    }

    func testBothRequestsAreSubmittedWhenNeitherIsPending() async {
        let manager = BackgroundTaskManager.shared
        var submitted: [String] = []
        await manager.scheduleMissingRequests(
            pendingIdentifiers: { [] }, submit: { submitted.append($0.identifier) }
        )
        XCTAssertEqual(submitted, BackgroundTaskManager.Kind.allCases.map(\.identifier))
        print("BACKGROUND_SCHEDULER_POLICY none_pending_submit_count=\(submitted.count)")
    }
}
