import XCTest
@testable import JimmyKit
@testable import Jimmy

/// Following a show from a `jimmy://subscribe` link always ends in something to show (#229).
@MainActor
final class LinkFollowerTests: XCTestCase {
    private let feedURL = URL(string: "https://example.com/feed.xml")!
    /// `AppModel.current` is weak, so something has to keep the model.
    private var model: AppModel?

    override func tearDown() async throws {
        model = nil
        LibraryStubURLProtocol.handler = nil
    }

    @discardableResult
    private func makeModel(handler: @escaping @Sendable (URLRequest) -> LibraryStubURLProtocol.Response) -> AppModel {
        LibraryStubURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let model = AppModel(
            databasePath: AppModel.temporaryDatabasePath(),
            feedFetcher: FeedFetcher(session: URLSession(configuration: configuration))
        )
        AppModel.current = model
        self.model = model
        return model
    }

    private nonisolated static let feedXML = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Night Trains</title>
          <item><title>One</title><enclosure url="https://example.com/1.mp3" length="1" type="audio/mpeg"/></item>
        </channel></rss>
        """.utf8)

    // MARK: - Links

    private func parse(_ link: String) throws -> DeepLink? {
        try DeepLinkRouter.shared.parse(url: XCTUnwrap(URL(string: link)))
    }

    func testASubscribeLinkCarriesItsFeed() throws {
        XCTAssertEqual(try parse("jimmy://subscribe?url=https%3A%2F%2Fexample.com%2Ffeed.xml"), .subscribe(feedURL))
        XCTAssertEqual(try parse("jimmy://subscribe?url=feed://example.com/feed.xml"), .subscribe(feedURL))
        XCTAssertEqual(try parse("jimmy://follow?url=https://example.com/feed.xml"), .subscribe(feedURL))
    }

    func testASubscribeLinkWithNoUsableAddressIsStillASubscribeLink() throws {
        for query in ["", "?url=", "?url=%20", "?url=not%20a%20link", "?url=file:///etc/hosts", "?url=https://", "?feed=x"] {
            XCTAssertEqual(try parse("jimmy://subscribe" + query), .subscribe(nil), query)
        }
        XCTAssertNil(try parse("jimmy://unknown"))
    }

    // MARK: - Outcomes

    func testFollowingANewShowSaysSo() async throws {
        let model = makeModel { _ in .ok(Self.feedXML) }
        let follower = LinkFollower()

        await follower.follow(feedURL)

        XCTAssertEqual(follower.outcome, .followed(title: "Night Trains"))
        let saved = try await model.readyStore?.podcasts().map(\.feedURL)
        XCTAssertEqual(saved, [feedURL])
    }

    func testAShowAlreadyFollowedSaysSoWithoutTheNetwork() async throws {
        let model = makeModel { _ in .ok(Self.feedXML) }
        _ = try await model.subscribe(feedURL: feedURL)
        LibraryStubURLProtocol.handler = { _ in .httpError(statusCode: 500) }
        let follower = LinkFollower()

        await follower.follow(feedURL)

        XCTAssertEqual(follower.outcome, .alreadyFollowing(title: "Night Trains"))
    }

    func testAServerErrorIsReportedAndCanBeRetried() async throws {
        makeModel { _ in .httpError(statusCode: 500) }
        let follower = LinkFollower()

        await follower.follow(feedURL)
        guard case .failed(_, feedURL) = follower.outcome else {
            return XCTFail("Expected a failure, got \(String(describing: follower.outcome))")
        }

        LibraryStubURLProtocol.handler = { _ in .ok(Self.feedXML) }
        await follower.follow(feedURL)
        XCTAssertEqual(follower.outcome, .followed(title: "Night Trains"))
    }

    func testALinkWithNoAddressIsReported() async {
        let follower = LinkFollower()

        await follower.follow(nil)

        XCTAssertEqual(follower.outcome, .failed(.invalidLink, feedURL: nil))
    }

    func testTheRouterReportsAFailureInsteadOfDroppingIt() async throws {
        makeModel { _ in .httpError(statusCode: 500) }
        LinkFollower.shared.outcome = nil
        ShellStore.shared.sheet = .settings
        // Keeps the test app's own shell from showing the outcome before it is read here.
        Onboarding.shared.isPresented = true
        defer {
            Onboarding.shared.isPresented = false
            LinkFollower.shared.outcome = nil
        }

        DeepLinkRouter.shared.navigate(to: .subscribe(feedURL))
        let deadline = Date().addingTimeInterval(3)
        while LinkFollower.shared.outcome == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }

        guard case .failed(_, feedURL) = LinkFollower.shared.outcome else { return XCTFail("The failure was dropped") }
        XCTAssertNil(ShellStore.shared.sheet)
    }

    func testASlowFollowShowsProgressAndASecondTapAddsNoRequest() async throws {
        let gate = HeldRefreshResponse()
        makeModel { _ in .heldHTTPError(gate) }
        let follower = LinkFollower()
        let feedURL = feedURL

        let first = Task { await follower.follow(feedURL) }
        try await Task.sleep(for: .seconds(SpinnerDelay.seconds * 2))
        XCTAssertTrue(follower.isSlow)
        XCTAssertNil(follower.outcome)

        // Returns at once: with a request of its own it would wait for the held response.
        await follower.follow(feedURL)
        XCTAssertNil(follower.outcome)

        gate.release()
        await first.value
        XCTAssertFalse(follower.isSlow)
        XCTAssertNotNil(follower.outcome)
    }

    /// The answer and the spinner's timer can both be waiting for the main actor, the answer first.
    func testProgressDoesNotOutliveTheFollow() async throws {
        let gate = HeldRefreshResponse()
        makeModel { _ in .heldHTTPError(gate) }
        let follower = LinkFollower()
        let feedURL = feedURL

        let follow = Task { await follower.follow(feedURL) }
        try await Task.sleep(for: .seconds(SpinnerDelay.seconds / 2))
        gate.release()
        holdMainActor(for: SpinnerDelay.seconds)
        await follow.value
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertFalse(follower.isSlow)
    }

    private func holdMainActor(for seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    // MARK: - Error text

    func testAnErrorWithItsOwnTextIsShownAsIs() {
        struct Described: LocalizedError { var errorDescription: String? { "There is no secure version of this internet address." } }

        XCTAssertEqual(
            SubscriptionError.mapping(Described()),
            .unknownError("There is no secure version of this internet address.")
        )
    }
}
