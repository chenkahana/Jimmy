import Foundation
import Testing
@testable import JimmyKit

/// Secure addresses, redirects and announced moves. See the serialization note on `StubbedNetworkTests`.
extension StubbedNetworkTests {
    private static func feed(_ title: String, newURL: String? = nil) -> Data {
        let move = newURL.map { "<itunes:new-feed-url>\($0)</itunes:new-feed-url>" } ?? ""
        return Data("""
            <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>\(title)</title>\(move)
            <item><title>Ep</title><guid>g1</guid><enclosure url="https://example.com/ep.mp3" type="audio/mpeg"/></item>
            </channel></rss>
            """.utf8)
    }

    /// Answers by address and records every request, in order.
    private func serve(_ responses: [String: StubResponse]) -> LockedBox<[URLRequest]> {
        let requests = LockedBox<[URLRequest]>([])
        StubURLProtocol.handler = { request in
            requests.set(requests.get() + [request])
            return responses[request.url?.absoluteString ?? ""] ?? .status(404)
        }
        return requests
    }

    private func refresh(_ address: String, announced: String? = nil, isDue: Bool = true, taken: [String] = [],
                         etag: String? = nil, fingerprint: String? = nil) async -> FeedRefreshOutcome {
        let request = FeedRefreshRequest(
            podcastID: UUID(), feedURL: URL(string: address)!, etag: etag, fingerprint: fingerprint,
            announcedURL: announced.flatMap { URL(string: $0) }, isAnnouncedURLDue: isDue,
            takenFeedKeys: Set(([address] + taken).map { FeedURLNormalizer.key(for: URL(string: $0)!) })
        )
        return await FeedRefresher.refresh([request], fetcher: FeedFetcher(session: .stubbed()))[0]
    }

    private func title(_ outcome: FeedRefreshOutcome) -> String? {
        guard case .success(.updated(let parsed, _, _)) = outcome.result else { return nil }
        return parsed.podcast.title
    }

    // MARK: - Secure addresses

    @Test func anHTTPFeedIsReadOverHTTPS() async throws {
        let requests = serve(["https://a.example.com/feed": .ok(data: Self.feed("A"))])
        let result = try await FeedFetcher(session: .stubbed()).fetch(
            from: URL(string: "http://a.example.com/feed")!, etag: nil, lastModified: nil
        )
        guard case .fetched(_, _, _, nil) = result else { Issue.record("unexpected \(result)"); return }
        #expect(requests.get().map(\.url?.absoluteString) == ["https://a.example.com/feed"])
    }

    @Test(arguments: [URLError.Code.cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted])
    func anHTTPFeedWithoutAWorkingHTTPSAddressSaysSo(_ code: URLError.Code) async {
        StubURLProtocol.handler = { _ in StubResponse(outcome: .failure(URLError(code))) }
        await #expect(throws: FeedFetchError.insecureAddress) {
            _ = try await FeedFetcher(session: .stubbed()).fetch(
                from: URL(string: "http://a.example.com/feed")!, etag: nil, lastModified: nil
            )
        }
    }

    @Test func beingOfflineIsNotCalledInsecure() async {
        StubURLProtocol.handler = { _ in StubResponse(outcome: .failure(URLError(.notConnectedToInternet))) }
        await #expect(throws: URLError.self) {
            _ = try await FeedFetcher(session: .stubbed()).fetch(
                from: URL(string: "http://a.example.com/feed")!, etag: nil, lastModified: nil
            )
        }
    }

    @Test func redirectsToHTTPAreFollowedOverHTTPS() async {
        let requests = serve([
            "https://a.example.com/feed": .redirect(302, to: "http://b.example.com/feed"),
            "https://b.example.com/feed": .ok(data: Self.feed("B")),
        ])
        let outcome = await refresh("https://a.example.com/feed")
        #expect(title(outcome) == "B")
        #expect(requests.get().last?.url?.absoluteString == "https://b.example.com/feed")
    }

    @Test func aSecureAddressThatSendsReadersBackToHTTPIsInsecure() async {
        _ = serve(["https://a.example.com/feed": .redirect(301, to: "http://a.example.com/feed")])
        await #expect(throws: FeedFetchError.insecureAddress) {
            _ = try await FeedFetcher(session: .stubbed()).fetch(
                from: URL(string: "http://a.example.com/feed")!, etag: nil, lastModified: nil
            )
        }
    }

    // MARK: - Permanent redirects

    @Test(arguments: [301, 308])
    func aPermanentRedirectMovesTheShow(_ code: Int) async {
        let requests = serve([
            "https://a.example.com/feed": .redirect(code, to: "https://b.example.com/feed"),
            "https://b.example.com/feed": .redirect(302, to: "https://cdn.example.com/feed"),
            "https://cdn.example.com/feed": .ok(data: Self.feed("B"), headers: ["ETag": "b1"]),
        ])
        let outcome = await refresh("https://a.example.com/feed", etag: "a1")
        #expect(title(outcome) == "B")
        #expect(outcome.movedTo?.absoluteString == "https://b.example.com/feed")
        #expect(requests.get().map { $0.value(forHTTPHeaderField: "If-None-Match") } == ["a1", nil, nil])
    }

    @Test(arguments: [302, 307])
    func aTemporaryRedirectDoesNot(_ code: Int) async {
        let requests = serve([
            "https://a.example.com/feed": .redirect(code, to: "https://b.example.com/feed"),
            "https://b.example.com/feed": .redirect(301, to: "https://c.example.com/feed"),
            "https://c.example.com/feed": .ok(data: Self.feed("C")),
        ])
        let outcome = await refresh("https://a.example.com/feed", etag: "a1")
        #expect(title(outcome) == "C")
        #expect(outcome.movedTo == nil)
        #expect(requests.get().last?.value(forHTTPHeaderField: "If-None-Match") == "a1")
    }

    @Test func aPermanentRedirectToAWebPageOrATakenAddressDoesNotMoveTheShow() async {
        _ = serve([
            "https://a.example.com/feed": .redirect(301, to: "https://b.example.com/"),
            "https://b.example.com/": .ok(data: Data("<html><body>Goodbye</body></html>".utf8)),
        ])
        guard case .failure(.parse(.notAFeed)) = await refresh("https://a.example.com/feed").result else {
            Issue.record("expected notAFeed")
            return
        }

        _ = serve([
            "https://a.example.com/feed": .redirect(301, to: "https://b.example.com/feed"),
            "https://b.example.com/feed": .ok(data: Self.feed("B")),
        ])
        let outcome = await refresh("https://a.example.com/feed", taken: ["http://b.example.com/feed/"])
        #expect(title(outcome) == "B")
        #expect(outcome.movedTo == nil)
    }

    // MARK: - itunes:new-feed-url

    @Test func anAnnouncedAddressIsUsedOnceItAnswersWithAFeed() async {
        _ = serve([
            "https://a.example.com/feed": .ok(data: Self.feed("A", newURL: "http://b.example.com/feed")),
            "https://b.example.com/feed": .ok(data: Self.feed("B", newURL: "https://b.example.com/feed"), headers: ["ETag": "b1"]),
        ])
        let outcome = await refresh("https://a.example.com/feed")
        guard case .success(.updated(let parsed, let etag, _)) = outcome.result else { Issue.record("no feed"); return }
        #expect(parsed.podcast.title == "B")
        #expect(etag == "b1")
        #expect(outcome.movedTo?.absoluteString == "https://b.example.com/feed")
    }

    @Test(arguments: [
        StubResponse.status(500), .ok(data: Data("<html></html>".utf8)), .ok(data: Data("<rss><channel><item>".utf8)),
    ])
    func anAnnouncedAddressThatDoesNotWorkIsIgnored(_ answer: StubResponse) async {
        _ = serve([
            "https://a.example.com/feed": .ok(data: Self.feed("A", newURL: "https://b.example.com/feed")),
            "https://b.example.com/feed": answer,
        ])
        let outcome = await refresh("https://a.example.com/feed")
        #expect(title(outcome) == "A")
        #expect(outcome.movedTo == nil)
        #expect(outcome.fingerprint != nil)
    }

    @Test func addressesThatPointAtEachOtherAreLeftAlone() async {
        _ = serve([
            "https://a.example.com/feed": .ok(data: Self.feed("A", newURL: "https://b.example.com/feed")),
            "https://b.example.com/feed": .ok(data: Self.feed("B", newURL: "https://c.example.com/feed")),
            "https://c.example.com/feed": .ok(data: Self.feed("C", newURL: "https://a.example.com/feed")),
        ])
        let loop = await refresh("https://a.example.com/feed")
        #expect(title(loop) == "A")
        #expect(loop.movedTo == nil)

        _ = serve([
            "https://a.example.com/feed": .redirect(301, to: "https://b.example.com/feed"),
            "https://b.example.com/feed": .ok(data: Self.feed("B", newURL: "https://a.example.com/feed")),
        ])
        let redirected = await refresh("https://a.example.com/feed")
        #expect(title(redirected) == "B")
        #expect(redirected.movedTo == nil)
    }

    @Test func aFollowedAnnouncedAddressIsNotEvenRead() async {
        let requests = serve(["https://a.example.com/feed": .ok(data: Self.feed("A", newURL: "https://b.example.com/feed"))])
        let outcome = await refresh("https://a.example.com/feed", taken: ["https://b.example.com/feed"])
        #expect(title(outcome) == "A")
        #expect(outcome.movedTo == nil)
        #expect(requests.get().count == 1)
    }

    @Test(arguments: [StubResponse.status(404), .notModified()])
    func theSavedNewAddressIsTriedWhenTheOldOneFailsOrHasNotChanged(_ answer: StubResponse) async {
        _ = serve(["https://a.example.com/feed": answer, "https://b.example.com/feed": .ok(data: Self.feed("B"))])
        let outcome = await refresh("https://a.example.com/feed", announced: "https://b.example.com/feed")
        #expect(title(outcome) == "B")
        #expect(outcome.movedTo?.absoluteString == "https://b.example.com/feed")
    }

    @Test func aSavedNewAddressAlreadyTriedTodayWaitsWhileTheOldOneWorks() async {
        let old = "https://a.example.com/feed", new = "https://b.example.com/feed"
        let body = Self.feed("A", newURL: new)
        for answer in [StubResponse.notModified(), .ok(data: body)] {
            let requests = serve([old: answer, new: .ok(data: Self.feed("B"))])
            let outcome = await refresh(old, announced: new, isDue: false, fingerprint: FeedParser.fingerprint(of: body))
            #expect(outcome.movedTo == nil)
            #expect(requests.get().count == 1)
        }
        // Changed, but with the same announcement.
        let requests = serve([old: .ok(data: body), new: .ok(data: Self.feed("B"))])
        #expect(title(await refresh(old, announced: new, isDue: false)) == "A")
        #expect(requests.get().count == 1)
        // A new announcement, and a dead old address, don't wait.
        #expect(title(await refresh(old, announced: "https://c.example.com/feed", isDue: false)) == "B")
        _ = serve([new: .ok(data: Self.feed("B"))])
        #expect(title(await refresh(old, announced: new, isDue: false)) == "B")
    }

    // MARK: - Unchanged feeds

    @Test func anIdenticalBodyIsNotParsedAgain() async {
        let body = Self.feed("A")
        _ = serve(["https://a.example.com/feed": .ok(data: body, headers: ["ETag": "a2", "Last-Modified": "today"])])
        let outcome = await refresh("https://a.example.com/feed", fingerprint: FeedParser.fingerprint(of: body))
        guard case .success(.unchanged("a2", "today")) = outcome.result else {
            Issue.record("expected .unchanged, got \(outcome.result)")
            return
        }
        #expect(title(await refresh("https://a.example.com/feed", fingerprint: "other")) == "A")
    }

    @Test func aCutOffFeedIsReadAgainNextTime() async {
        _ = serve(["https://a.example.com/feed": .ok(
            data: Self.feed("A").dropLast(10), headers: ["ETag": "a2", "Last-Modified": "today"]
        )])
        let outcome = await refresh("https://a.example.com/feed")
        guard case .success(.updated(let parsed, nil, nil)) = outcome.result else { Issue.record("no feed"); return }
        #expect(parsed.isPartial)
        #expect(outcome.fingerprint == nil)
    }
}
