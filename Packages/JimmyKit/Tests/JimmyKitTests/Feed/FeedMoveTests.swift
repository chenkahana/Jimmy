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
            announcedURL: announced.flatMap { URL(string: $0) }, isMoveDue: isDue,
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

    // MARK: - Going back to a former address

    private static let old = "https://a.example.com/feed", new = "https://b.example.com/feed"

    private func followedShow() async throws -> (store: Store, show: Podcast) {
        let store = try Store(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("jimmykit-move-\(UUID().uuidString).sqlite").path)
        let url = URL(string: Self.old)!
        let parsed = try FeedParser.parse(data: Self.feed("A"), podcastID: UUID(), feedURL: url)
        return (store, try await store.subscribe(feedURL: url, parsed: parsed))
    }

    /// A whole refresh, from the store and back. Returns the show's address and whether its feed was read.
    private func refresh(_ store: Store, now: Date = Date()) async throws -> (address: String, succeeded: Bool) {
        let requests = try await store.feedRefreshRequests(for: try await store.podcasts(), now: now)
        try await store.recordFeedDispatch(requests.map(\.podcastID), at: now)
        let outcome = try #require(await FeedRefresher.refresh(requests, fetcher: FeedFetcher(session: .stubbed())).first)
        try await store.apply(outcome)
        let succeeded = if case .success = outcome.result { true } else { false }
        return (try #require(try await store.podcasts().first?.feedURL.absoluteString), succeeded)
    }

    private static let unrelated = Data("""
        <rss version="2.0"><channel><title>Unrelated</title><item><title>Buy</title><guid>s1</guid>
        <enclosure url="https://example.com/s.mp3" type="audio/mpeg"/></item></channel></rss>
        """.utf8)

    /// The old domain has another owner now, and the new address fails once.
    @Test func aShowNeverReturnsToAFeedWithNoneOfItsEpisodes() async throws {
        let (store, show) = try await followedShow()
        _ = serve([Self.old: .redirect(301, to: Self.new), Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store) == (Self.new, true))
        let before = try await store.episodes(podcastID: show.id)

        for failure in [StubResponse.status(503), .ok(data: Data("<html></html>".utf8))] {
            _ = serve([Self.old: .ok(data: Self.unrelated), Self.new: failure])
            #expect(try await refresh(store) == (Self.new, false))
        }
        #expect(try await store.podcasts().map(\.title) == ["B"])
        #expect(try await store.episodes(podcastID: show.id) == before)
        #expect(try await store.feedRefreshRequests(for: [show]).first?.announcedURL == nil)
    }

    /// One of the two is enough: a publisher can change either.
    @Test(arguments: [("g1", "https://cdn.example.com/other.mp3", true), ("g9", "https://example.com/ep.mp3", true),
                      ("g9", "https://cdn.example.com/other.mp3", false)])
    func aSharedGUIDOrAudioAddressMakesItTheShowsFeed(_ guid: String, _ audio: String, _ returns: Bool) async throws {
        let (store, _) = try await followedShow()
        _ = serve([Self.old: .redirect(301, to: Self.new), Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store) == (Self.new, true))
        let copy = Data("""
            <rss version="2.0"><channel><title>A</title><item><title>Ep</title><guid>\(guid)</guid>
            <enclosure url="\(audio)" type="audio/mpeg"/></item></channel></rss>
            """.utf8)
        _ = serve([Self.old: .ok(data: copy), Self.new: .status(503)])
        #expect(try await refresh(store) == (returns ? Self.old : Self.new, returns))
    }

    /// The old address still answers, with a copy that no longer changes and says nothing about a move.
    @Test func aShowGoesBackTheNextDayToAnAddressThatFailedForAWhile() async throws {
        let (store, _) = try await followedShow()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        func after(_ days: Double) -> Date { day.addingTimeInterval(days * 86_400) }
        _ = serve([Self.old: .redirect(301, to: Self.new), Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store, now: day) == (Self.new, true))
        let copy = StubResponse.ok(data: Self.feed("Copy"))
        _ = serve([Self.old: copy, Self.new: .status(503)])
        #expect(try await refresh(store, now: day) == (Self.old, true))

        // Not again today, and only one try a day while it stays down or belongs to someone else.
        var requests = serve([Self.old: copy, Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store, now: day) == (Self.old, true))
        #expect(requests.get().count == 1)
        for (number, answer) in [StubResponse.status(503), .ok(data: Self.unrelated)].enumerated() {
            requests = serve([Self.old: copy, Self.new: answer])
            for _ in 0..<2 { #expect(try await refresh(store, now: after(Double(number + 1))) == (Self.old, true)) }
            #expect(requests.get().count == 3)
        }

        // Whether the old copy is unchanged, not modified or changed.
        for (number, answer) in [copy, .notModified(), .ok(data: Self.feed("Copy 2"))].enumerated() {
            let now = after(Double(number + 3))
            _ = serve([Self.old: answer, Self.new: .ok(data: Self.feed("B"))])
            #expect(try await refresh(store, now: now) == (Self.new, true))
            _ = serve([Self.old: copy, Self.new: .status(503)])
            #expect(try await refresh(store, now: now) == (Self.old, true))
        }
    }

    /// A permanent redirect to a signed address: it changes every time, and stops working.
    @Test func aShowReturnsFromAnAddressThatExpiredAndStays() async throws {
        let (store, show) = try await followedShow()
        func signed(_ number: Int) -> String { "https://s3.example.com/feed.xml?expires=\(number)" }
        _ = serve([Self.old: .redirect(301, to: signed(1)), signed(1): .ok(data: Self.feed("A1"))])
        #expect(try await refresh(store) == (signed(1), true))

        for number in 2...4 {
            let requests = serve([Self.old: .redirect(301, to: signed(number)), signed(number): .ok(data: Self.feed("A\(number)"))])
            #expect(try await refresh(store) == (Self.old, true))
            #expect(requests.get().count == (number == 2 ? 3 : 2))
        }
        #expect(try await store.podcasts().map(\.id) == [show.id])
        #expect(try await store.podcasts().map(\.title) == ["A4"])
        #expect(try await store.currentFeedURL(for: URL(string: signed(1))!).absoluteString == Self.old)

        // A redirect to somewhere else is still a move.
        _ = serve([Self.old: .redirect(301, to: Self.new), Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store) == (Self.new, true))
    }

    @Test func anAnnouncedAddressThatFailedIsTriedAgainTheNextDay() async throws {
        let (store, _) = try await followedShow()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let announcing = StubResponse.ok(data: Self.feed("A", newURL: Self.new))
        _ = serve([Self.old: announcing, Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store, now: day) == (Self.new, true))

        _ = serve([Self.old: announcing, Self.new: .status(503)])
        #expect(try await refresh(store, now: day) == (Self.old, true))
        let requests = serve([Self.old: announcing, Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store, now: day) == (Self.old, true))
        #expect(requests.get().count == 1)
        // One try, though the address is both the announced one and the one the show left.
        for answer in [announcing, .ok(data: Self.feed("A2", newURL: Self.new))].enumerated() {
            let down = serve([Self.old: answer.element, Self.new: .status(503)])
            #expect(try await refresh(store, now: day.addingTimeInterval(Double(answer.offset + 1) * 86_400)) == (Self.old, true))
            #expect(down.get().count == 2)
        }
        _ = serve([Self.old: announcing, Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store, now: day.addingTimeInterval(3 * 86_400)) == (Self.new, true))
    }

    @Test func aFormerAddressIsReadOnlyWhenTheCurrentOneFails() async throws {
        let (store, _) = try await followedShow()
        _ = serve([Self.old: .redirect(301, to: Self.new), Self.new: .ok(data: Self.feed("B"))])
        #expect(try await refresh(store) == (Self.new, true))

        for answer in [StubResponse.ok(data: Self.feed("B2")), .ok(data: Self.feed("B2").dropLast(10)), .notModified()] {
            let requests = serve([Self.old: .ok(data: Self.feed("A")), Self.new: answer])
            #expect(try await refresh(store) == (Self.new, true))
            #expect(requests.get().count == 1)
        }
        // Nothing complete at the old address either, so the show stays.
        for answer in [StubResponse.status(410), .ok(data: Data("<html></html>".utf8)), .ok(data: Self.feed("A").dropLast(10))] {
            _ = serve([Self.old: answer, Self.new: .status(404)])
            #expect(try await refresh(store) == (Self.new, false))
        }
        // A web page where the feed was is a failure too.
        _ = serve([Self.old: .ok(data: Self.feed("A")), Self.new: .ok(data: Data("<html></html>".utf8))])
        #expect(try await refresh(store) == (Self.old, true))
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
