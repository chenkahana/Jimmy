import Foundation
import Synchronization
import XCTest
@testable import JimmyKit
@testable import Jimmy

@MainActor
final class ExactRSSHeldFeedTests: XCTestCase {
    func testPublishedEpisodeWhileAnUnrelatedFeedIsHeld() async throws {
        let beforeFile = try XCTUnwrap(Bundle.main.url(forResource: "Proof-before", withExtension: "xml"))
        let afterFile = try XCTUnwrap(Bundle.main.url(forResource: "Proof-after", withExtension: "xml"))
        let before = try Data(contentsOf: beforeFile)
        let after = try Data(contentsOf: afterFile)
        let targetURL = URL(string: "https://rss-freshness.invalid/publisher.xml")!
        let slowURL = URL(string: "https://rss-freshness.invalid/unrelated.xml")!
        let gate = HeldExactFeedDelivery(before: before, after: after, target: targetURL)
        HeldExactFeedProtocol.state.withLock { $0 = gate }
        defer {
            gate.release()
            HeldExactFeedProtocol.state.withLock { $0 = nil }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldExactFeedProtocol.self]
        let model = AppModel(databasePath: directory.appendingPathComponent("jimmy.db").path,
                             feedFetcher: FeedFetcher(session: URLSession(configuration: configuration)))
        let target = try await model.subscribe(feedURL: targetURL)
        _ = try await model.subscribe(feedURL: slowURL)
        let store = try XCTUnwrap(model.readyStore)
        let clock = ContinuousClock()
        let readyUntil = clock.now.advanced(by: .seconds(2))
        while model.podcasts.count != 2, clock.now < readyUntil {
            try await clock.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.podcasts.count, 2)
        let original = try await store.episodes(podcastID: target.id, limit: 1).first?.title
        XCTAssertTrue(original?.hasPrefix("BASELINE_TITLE_PREFIX") == true)

        let refresh = Task { await model.refreshAll() }
        let requestsUntil = clock.now.advanced(by: .seconds(2))
        while !gate.hasBothRefreshRequests, clock.now < requestsUntil {
            try await clock.sleep(for: .milliseconds(20))
        }
        let sawBoth = gate.hasBothRefreshRequests
        let waitingUntil = clock.now.advanced(by: .seconds(7))
        var visibleWhileHeld = false
        while clock.now < waitingUntil && sawBoth {
            let current = try await store.episodes(podcastID: target.id, limit: 1).first?.title
            if current?.hasPrefix("TARGET_TITLE_PREFIX") == true {
                visibleWhileHeld = true
                break
            }
            try await clock.sleep(for: .milliseconds(30))
        }
        gate.release()
        await refresh.value
        XCTAssertTrue(sawBoth, "The new publisher payload must arrive and the unrelated request must still be held")
        let afterRelease = try await store.episodes(podcastID: target.id, limit: 1).first?.title
        XCTAssertTrue(afterRelease?.hasPrefix("TARGET_TITLE_PREFIX") == true, "The episode should be first after all responses settle")
        print("RSS_REPLAY_WHILE_UNRELATED_HELD=\(visibleWhileHeld) AFTER_RELEASE=\(afterRelease?.hasPrefix("TARGET_TITLE_PREFIX") == true)")
        XCTAssertEqual(visibleWhileHeld, EXPECT_VISIBLE_WHILE_HELD)
    }
}

private nonisolated final class HeldExactFeedDelivery: Sendable {
    private struct Phase: Sendable {
        var requests: [URL: Int] = [:]
        var released = false
        var pending: (@Sendable () -> Void)?
    }

    private let phase = Mutex(Phase())
    let before: Data
    let after: Data
    let target: URL

    init(before: Data, after: Data, target: URL) {
        self.before = before
        self.after = after
        self.target = target
    }

    var hasBothRefreshRequests: Bool {
        phase.withLock { ($0.requests[target] ?? 0) > 1 && $0.pending != nil }
    }

    func next(_ url: URL) -> Int {
        phase.withLock { state in
            state.requests[url, default: 0] += 1
            return state.requests[url, default: 0]
        }
    }

    func hold(_ callback: @escaping @Sendable () -> Void) {
        let alreadyReleased = phase.withLock { state in
            guard !state.released else { return true }
            state.pending = callback
            return false
        }
        if alreadyReleased { callback() }
    }

    func release() {
        let callback = phase.withLock { state in
            state.released = true
            let pending = state.pending
            state.pending = nil
            return pending
        }
        callback?()
    }
}

private nonisolated final class HeldExactFeedProtocol: URLProtocol, @unchecked Sendable {
    fileprivate static let state = Mutex<HeldExactFeedDelivery?>(nil)
    private static let unrelated = Data("<rss version=\"2.0\"><channel><title>Unrelated fixture</title><item><title>Baseline</title><enclosure url=\"https://example.invalid/file.mp3\" type=\"audio/mpeg\"/></item></channel></rss>".utf8)

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "rss-freshness.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let fixture = Self.state.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let requestNumber = fixture.next(url)
        if url == fixture.target {
            complete(url: url, status: 200, data: requestNumber == 1 ? fixture.before : fixture.after)
        } else if requestNumber == 1 {
            complete(url: url, status: 200, data: Self.unrelated)
        } else {
            fixture.hold { [weak self] in self?.complete(url: url, status: 504, data: nil) }
        }
    }

    private func complete(url: URL, status: Int, data: Data?) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
