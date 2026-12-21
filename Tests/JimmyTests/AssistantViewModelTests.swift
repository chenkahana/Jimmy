import XCTest
@testable import Jimmy

@MainActor
final class AssistantViewModelTests: XCTestCase {
    func testUnavailableViewModelExposesTheReasonAndNeverResponds() async {
        let actions = FakeAssistantActions()
        let reason = "Turn on Apple Intelligence in Settings to use the assistant."
        let viewModel = AssistantViewModel(
            actions: actions,
            availability: .unavailable(reason: reason),
            session: nil,
            confirmations: AssistantConfirmationBroker()
        )

        guard case .unavailable(let shownReason) = viewModel.availability else {
            return XCTFail("expected .unavailable")
        }
        XCTAssertEqual(shownReason, reason)

        // No session (the model's unavailable), so `send` must be a no-op rather than crash or
        // silently "respond".
        await viewModel.send("play something")
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testSendStreamsTheReplyIntoTheTranscript() async {
        let actions = FakeAssistantActions()
        let session = FakeAssistantModelSession()
        session.chunksToStream = ["Playing", "Playing \"The Daily\"."]
        let viewModel = AssistantViewModel(
            actions: actions,
            availability: .available,
            session: session,
            confirmations: AssistantConfirmationBroker()
        )

        await viewModel.send("play the daily")

        XCTAssertEqual(session.lastPrompt, "play the daily")
        XCTAssertEqual(viewModel.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(viewModel.messages.first?.text, "play the daily")
        XCTAssertEqual(viewModel.messages.last?.text, "Playing \"The Daily\".")
        XCTAssertFalse(viewModel.isResponding)
    }

    func testAssistantShowsFriendlyRetryWithoutRawModelError() async {
        let session = FakeAssistantModelSession()
        session.chunksToStream = ["Partial reply"]
        session.errorToThrow = NSError(domain: "SyntheticModelCatalog", code: 5000,
                                       userInfo: [NSLocalizedDescriptionKey: "private asset path"])
        let model = AssistantViewModel(actions: FakeAssistantActions(), availability: .available,
                                       session: session, confirmations: AssistantConfirmationBroker())
        await model.send("What's playing?")

        XCTAssertEqual(model.messages.last?.text, "The assistant isn't ready yet. Try again in a moment.")
        XCTAssertFalse(model.isResponding)
    }

    func testClearQueueOpensOneUIConfirmationWithoutAskingTheModel() async {
        let actions = FakeAssistantActions()
        let session = FakeAssistantModelSession()
        let broker = AssistantConfirmationBroker()
        let model = AssistantViewModel(actions: actions, availability: .available, session: session, confirmations: broker)
        await model.send(" Please clear my queue! ")

        XCTAssertNil(session.lastPrompt)
        XCTAssertEqual(model.messages.map(\.role), [.user])
        XCTAssertEqual(broker.pending, .clearQueue)
        XCTAssertEqual(actions.clearQueueCallCount, 0)
        broker.dismissPending()
        await model.confirmPending()
        XCTAssertEqual(actions.clearQueueCallCount, 0, "Cancel cannot clear the queue")
    }

    func testClearQueueQuestionsAndNegationsStillUseTheModel() async {
        let session = FakeAssistantModelSession()
        let broker = AssistantConfirmationBroker()
        let model = AssistantViewModel(actions: FakeAssistantActions(), availability: .available,
                                       session: session, confirmations: broker)
        for prompt in ["Clear my queue?", "Don't clear my queue", "Say 'clear my queue'", "Clear my queue and play this"] {
            await model.send(prompt)
            XCTAssertEqual(session.lastPrompt, prompt)
            XCTAssertNil(broker.pending)
        }
    }

    func testRapidConfirmCannotClearTwiceDuringAnOutstandingClear() async {
        let actions = FakeAssistantActions()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        actions.onClearQueue = {
            started.continuation.yield(())
            for await _ in release.stream { break }
        }
        let broker = AssistantConfirmationBroker()
        let model = AssistantViewModel(actions: actions, availability: .available,
                                       session: FakeAssistantModelSession(), confirmations: broker)
        await model.send("clear my queue")
        let first = Task { await model.confirmPending() }
        for await _ in started.stream { break }
        // Reentrant button tap while the first call is still waiting on the Store.
        XCTAssertNil(broker.pending)
        let second = Task { await model.confirmPending() }
        release.continuation.finish()
        await first.value
        await second.value
        XCTAssertEqual(actions.clearQueueCallCount, 1)
    }

    func testConfirmPendingRunsTheActionThroughTheSameBrokerTheToolsUse() async {
        let actions = FakeAssistantActions()
        let confirmations = AssistantConfirmationBroker()
        let viewModel = AssistantViewModel(
            actions: actions,
            availability: .available,
            session: nil,
            confirmations: confirmations
        )
        _ = confirmations.requestConfirmation(.clearQueue)

        await viewModel.confirmPending()

        XCTAssertEqual(actions.clearQueueCallCount, 1)
        XCTAssertNil(confirmations.pending)
    }
}
