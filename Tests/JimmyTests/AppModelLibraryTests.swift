import XCTest
@testable import JimmyKit
@testable import Jimmy

/// `AppModel`'s library surface (`subscribe`, `unsubscribe`, `refreshAll`/`refresh`) — the
/// Library screen's entire read/write path. Network access goes through a stubbed `URLSession`
/// (`LibraryStubURLProtocol`), the same approach JimmyKit's own feed tests use, so nothing here
/// ever touches the real network.
@MainActor
final class AppModelLibraryTests: XCTestCase {
    private func makeTempDatabasePath() -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppModelLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("jimmy.db").path
    }

    private func makeModel(handler: @escaping @Sendable (URLRequest) -> LibraryStubURLProtocol.Response) -> AppModel {
        LibraryStubURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let fetcher = FeedFetcher(session: URLSession(configuration: configuration))
        return AppModel(databasePath: makeTempDatabasePath(), feedFetcher: fetcher)
    }

    private func waitForPodcastCount(_ model: AppModel, toEqual count: Int, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if model.podcasts.count == count { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.podcasts.count, count)
    }

    private func waitForQueueCount(_ model: AppModel, toEqual count: Int, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if model.queue.count == count { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.queue.count, count)
    }

    /// `model.podcasts` is kept current by `store.observePodcasts()`'s background task, so a raw
    /// SQL write to the `podcasts` table (bypassing `AppModel`) needs a moment to show up there
    /// before something that reads `model.podcasts` (like `refreshAll()`) can see it.
    private func waitForAutoAddToQueue(_ model: AppModel, podcastID: UUID, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if model.podcasts.first(where: { $0.id == podcastID })?.autoAddToQueue == true { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.podcasts.first(where: { $0.id == podcastID })?.autoAddToQueue, true)
    }

    // MARK: - subscribe

    func testSubscribeFetchesParsesAndStoresThePodcastAndItsEpisodes() async throws {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 2)) }
        guard case .ready = model.launchState else { return XCTFail("store should open") }

        let podcast = try await model.subscribe(feedURL: feedURL)

        XCTAssertEqual(podcast.title, "Sample Show")
        XCTAssertEqual(podcast.feedURL, feedURL)
        await waitForPodcastCount(model, toEqual: 1)
    }

    func testSubscribeIsIdempotentOnFeedURL() async throws {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 2)) }
        guard case .ready = model.launchState else { return XCTFail("store should open") }

        let first = try await model.subscribe(feedURL: feedURL)
        let second = try await model.subscribe(feedURL: feedURL)

        XCTAssertEqual(first.id, second.id)
        await waitForPodcastCount(model, toEqual: 1)
    }

    // MARK: - unsubscribe

    func testUnsubscribeDequeuesEpisodesAndRemovesThePodcast() async throws {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 2)) }
        guard case .ready = model.launchState else { return XCTFail("store should open") }

        let podcast = try await model.subscribe(feedURL: feedURL)
        await waitForPodcastCount(model, toEqual: 1)
        let episodeID = try await model.readyStore!.episodes(podcastID: podcast.id)[0].id
        await model.enqueue(episodeID)
        await waitForQueueCount(model, toEqual: 1)

        await model.unsubscribe(podcast.id)

        await waitForPodcastCount(model, toEqual: 0)
        await waitForQueueCount(model, toEqual: 0)
    }

    // MARK: - refreshAll

    func testColdRefreshReadsSavedShowsBeforeObservationLoads() async throws {
        let path = makeTempDatabasePath()
        let feedURL = URL(string: "https://example.com/cold-refresh.xml")!
        let store = try Store(path: path)
        let seed = try FeedParser.parse(data: Self.feedXML(episodeCount: 1),
                                        podcastID: FeedIDs.generatePodcastID(from: feedURL), feedURL: feedURL)
        let podcast = try await store.subscribe(feedURL: feedURL, parsed: seed)

        LibraryStubURLProtocol.handler = { _ in .ok(Self.feedXML(episodeCount: 2)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let fetcher = FeedFetcher(session: URLSession(configuration: configuration))
        let model = AppModel(databasePath: path, feedFetcher: fetcher)

        XCTAssertFalse(model.hasLoadedPodcasts)
        await model.refreshAll()

        let episodes = try await store.episodes(podcastID: podcast.id)
        XCTAssertEqual(episodes.map(\.title), ["Episode 2", "Episode 1"])
    }

    func testRefreshAllAppliesNewEpisodesAndRecordsErrorsSeparately() async throws {
        let workingFeedURL = URL(string: "https://example.com/working.xml")!
        let brokenFeedURL = URL(string: "https://example.com/broken.xml")!

        // Both feeds fetch successfully at subscribe time — `brokenFeedURL` only starts
        // failing once the handler below is swapped in for the refresh.
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1, titlePrefix: "Working")) }
        guard case .ready = model.launchState else { return XCTFail("store should open") }

        _ = try await model.subscribe(feedURL: workingFeedURL)
        _ = try await model.subscribe(feedURL: brokenFeedURL)
        await waitForPodcastCount(model, toEqual: 2)

        // The working feed's second fetch returns one more episode than the first, so the
        // refresh has something genuinely new to insert; the broken feed now fails.
        LibraryStubURLProtocol.handler = { request in
            if request.url == brokenFeedURL {
                return .httpError(statusCode: 500)
            }
            return .ok(Self.feedXML(episodeCount: 2, titlePrefix: "Working"))
        }

        await model.refreshAll()

        let workingPodcastID = model.podcasts.first { $0.feedURL == workingFeedURL }!.id
        let brokenPodcastID = model.podcasts.first { $0.feedURL == brokenFeedURL }!.id

        let episodes = try await model.readyStore!.episodes(podcastID: workingPodcastID)
        XCTAssertEqual(episodes.count, 2)
        XCTAssertNil(model.lastRefreshErrors[workingPodcastID])
        XCTAssertNotNil(model.lastRefreshErrors[brokenPodcastID])
    }

    func testRefreshAllSavesCompletedFeedWithoutWaitingForAnUnrelatedFeed() async throws {
        let fastURL = URL(string: "https://example.com/fast.xml")!
        let slowURL = URL(string: "https://example.com/slow.xml")!
        let gate = HeldRefreshResponse()
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1)) }
        let fast = try await model.subscribe(feedURL: fastURL)
        let slow = try await model.subscribe(feedURL: slowURL)
        let store = try XCTUnwrap(model.readyStore)

        LibraryStubURLProtocol.handler = { request in
            request.url == slowURL ? .heldHTTPError(gate) : .ok(Self.feedXML(episodeCount: 2))
        }
        let refresh = Task { await model.refreshAll() }
        defer { gate.release() }

        // Never release the unrelated response until after the newest episode is queryable.
        let deadline = Date().addingTimeInterval(4)
        var titles: [String] = []
        while Date() < deadline {
            titles = try await store.episodes(podcastID: fast.id).map(\.title)
            if titles == ["Episode 2", "Episode 1"] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(titles, ["Episode 2", "Episode 1"])
        gate.release()
        await refresh.value
        XCTAssertNotNil(model.lastRefreshErrors[slow.id])
        XCTAssertNil(model.lastRefreshErrors[fast.id])
    }

    func testBackgroundHandlerCommitsNewlyPublishedEpisode() async throws {
        let url = URL(string: "https://example.com/background.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1)) }
        let podcast = try await model.subscribe(feedURL: url)
        LibraryStubURLProtocol.handler = { _ in .ok(Self.feedXML(episodeCount: 2)) }

        let completed = await BackgroundTaskManager.shared.performImmediateRefresh(model: model)

        let store = try XCTUnwrap(model.readyStore)
        let titles = try await store.episodes(podcastID: podcast.id).map(\.title)
        XCTAssertTrue(completed)
        XCTAssertEqual(titles, ["Episode 2", "Episode 1"])
        print("BACKGROUND_HANDLER_FIXTURE completed=\(completed) stored_newest_first=\(titles == ["Episode 2", "Episode 1"])")
    }

    func testRSSRefreshDoesNotWaitForInFlightPriorityModel() async throws {
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1)) }
        let url = URL(string: "https://example.invalid/independent-refresh.xml")!
        let podcast = try await model.subscribe(feedURL: url)
        let other = try await model.subscribe(feedURL: URL(string: "https://example.invalid/second-fixture.xml")!)
        let store = try XCTUnwrap(model.readyStore)
        let gate = HintTestGate()
        let facts = FeedRefreshEvidence(queuedEpisodes: 1)
        let snapshot = Store.FeedPrioritySnapshot(evidence: [podcast.id: facts, other.id: facts])
        let inference = Task { @MainActor in
            await model.feedPriorityHintUpdater.updateIfDue(now: Date(), load: { snapshot }, save: { _ in },
                                                            isAvailable: { true }, infer: { _ in
                await gate.hold()
                return [0]
            })
        }
        defer { inference.cancel(); gate.release() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !gate.started, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(gate.started)
        LibraryStubURLProtocol.handler = { _ in .ok(Self.feedXML(episodeCount: 2)) }
        let refreshing = Task { await model.refreshAll() }
        defer { refreshing.cancel() }
        let fetchDeadline = ContinuousClock.now.advanced(by: .seconds(4))
        var titles = [String]()
        while ContinuousClock.now < fetchDeadline {
            titles = try await store.episodes(podcastID: podcast.id).map(\.title)
            if titles.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        // The fake model is still held at this assertion; only the feed can produce Episode 2.
        XCTAssertEqual(titles, ["Episode 2", "Episode 1"])
        gate.release()
        await inference.value
        _ = await refreshing.value
    }

    func testRefreshAllAutoAddsNewEpisodesToQueueWhenEnabled() async throws {
        let feedURL = URL(string: "https://example.com/auto-add.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1)) }
        guard case .ready = model.launchState else { return XCTFail("store should open") }

        let podcast = try await model.subscribe(feedURL: feedURL)
        await waitForPodcastCount(model, toEqual: 1)

        // `subscribe` doesn't expose `autoAddToQueue`; flip it directly on the row, the way the
        // Library screen's podcast-settings toggle would.
        try await model.readyStore!.pool.write { db in
            try db.execute(sql: "UPDATE podcasts SET autoAddToQueue = 1 WHERE id = ?", arguments: [podcast.id.uuidString])
        }
        await waitForAutoAddToQueue(model, podcastID: podcast.id)

        LibraryStubURLProtocol.handler = { _ in .ok(Self.feedXML(episodeCount: 2)) }
        await model.refreshAll()

        await waitForQueueCount(model, toEqual: 1)
    }

    func testRefreshSendsTheSavedLastModifiedDate() async throws {
        let sent = SentHeaders()
        let model = makeModel { request in
            sent.record(request.value(forHTTPHeaderField: "If-Modified-Since"))
            return .ok(Self.feedXML(episodeCount: 1), headers: ["Last-Modified": "Mon, 01 Jan 2024 00:00:00 GMT"])
        }
        let podcast = try await model.subscribe(feedURL: URL(string: "https://example.com/conditional.xml")!)
        await model.refreshAll()
        await model.refresh(podcast.id)
        XCTAssertEqual(sent.values, [nil, "Mon, 01 Jan 2024 00:00:00 GMT", "Mon, 01 Jan 2024 00:00:00 GMT"])
    }

    func testFollowingAMovedShowsOldAddressReturnsTheMovedShow() async throws {
        let oldURL = URL(string: "https://example.com/old.xml")!
        let newURL = URL(string: "https://example.com/new.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1)) }
        let podcast = try await model.subscribe(feedURL: oldURL)

        LibraryStubURLProtocol.handler = { request in
            .ok(Self.feedXML(episodeCount: request.url == newURL ? 2 : 1, newFeedURL: newURL))
        }
        await model.refreshAll()
        LibraryStubURLProtocol.handler = { request in
            request.url == newURL ? .ok(Self.feedXML(episodeCount: 2, newFeedURL: newURL)) : .httpError(statusCode: 410)
        }
        await model.refreshAll()
        XCTAssertTrue(model.lastRefreshErrors.isEmpty)

        let followed = try await model.subscribe(feedURL: oldURL)
        XCTAssertEqual(followed.id, podcast.id)
        XCTAssertEqual(followed.feedURL, newURL)
        let store = try XCTUnwrap(model.readyStore)
        let shows = try await store.podcasts()
        let episodes = try await store.episodes(podcastID: podcast.id)
        XCTAssertEqual(shows.count, 1)
        XCTAssertEqual(episodes.map(\.title), ["Episode 2", "Episode 1"])
    }

    func testAMovedShowIsFollowedAtItsOldAddressToo() async throws {
        let oldURL = URL(string: "https://example.com/old.xml")!
        let newURL = URL(string: "https://example.com/new.xml")!
        let model = makeModel { _ in .ok(Self.feedXML(episodeCount: 1, newFeedURL: newURL)) }
        AppModel.current = model
        defer { AppModel.current = nil }
        let podcast = try await model.subscribe(feedURL: oldURL)
        await model.refreshAll()
        await waitUntil { model.podcasts.first?.feedURL == newURL }

        let discovery = DiscoveryViewModel(directory: PodcastDirectory(), chartsCacheURL: nil)
        XCTAssertEqual(discovery.followedFeedKeys(), Set([oldURL, newURL].map(FeedURLNormalizer.key)))

        // The new address is gone and the old one works again: following still finds the show.
        LibraryStubURLProtocol.handler = { request in
            request.url == oldURL ? .ok(Self.feedXML(episodeCount: 1)) : .httpError(statusCode: 410)
        }
        let followed = try await model.subscribe(feedURL: oldURL)
        XCTAssertEqual(followed.id, podcast.id)

        // Another show at the old address must not become a new address for this one.
        LibraryStubURLProtocol.handler = { request in
            guard request.url == oldURL else { return .httpError(statusCode: 410) }
            return .ok(Data("""
                <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Unrelated</title>
                <itunes:new-feed-url>https://example.com/unrelated.xml</itunes:new-feed-url><item><title>Buy</title>
                <enclosure url="https://example.com/unrelated.mp3" type="audio/mpeg"/></item></channel></rss>
                """.utf8))
        }
        do {
            _ = try await model.subscribe(feedURL: oldURL)
            XCTFail("expected the failure of the show's own address")
        } catch {
            XCTAssertEqual(error as? FeedFetchError, .http(statusCode: 410))
        }
        let links = try await XCTUnwrap(model.readyStore).shareLinks(podcastID: podcast.id)
        XCTAssertNotEqual(links?.movedFeedURL?.lastPathComponent, "unrelated.xml")

        await model.unsubscribe(podcast.id)
        await waitUntil { model.podcasts.isEmpty }
        XCTAssertEqual(discovery.followedFeedKeys(), [])
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition())
    }

    // MARK: - Unfollowed preview Queue

    func testAPreviewOfAFollowedShowAddsTheStoredEpisodeWhenItsAudioAddressChanged() async throws {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        @Sendable func feed(_ token: Int) -> LibraryStubURLProtocol.Response {
            .ok(Data("""
                <rss version="2.0"><channel><title>Show</title><item><title>One</title><guid>g1</guid>
                <enclosure url="https://example.com/1.mp3?t=\(token)" type="audio/mpeg"/></item></channel></rss>
                """.utf8))
        }
        let model = makeModel { _ in feed(1) }
        let podcast = try await model.subscribe(feedURL: feedURL)
        LibraryStubURLProtocol.handler = { _ in feed(2) }
        let preview = try await model.previewPodcast(feedURL: feedURL)
        let result = try await model.appendPreviewEpisode(preview.episodes[0], from: preview.podcast.asLegacyPodcast())

        let stored = try await XCTUnwrap(model.readyStore).episodes(podcastID: podcast.id)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(result, .appended(stored[0].id))
        XCTAssertEqual(stored[0].audioURL?.query, "t=2")
    }

    func testAppendPreviewCommitsWithoutFetchingOrFollowing() async throws {
        let requests = RequestCounter()
        let model = makeModel { _ in
            requests.record()
            return .httpError(statusCode: 500)
        }
        let feed = URL(string: "https://example.invalid/ck248.xml")!
        let show = JimmyKit.Podcast(id: FeedIDs.generatePodcastID(from: feed),
                                    title: "C", cleanTitle: "C", author: "Fixture", feedURL: feed)
        let preview = JimmyKit.Episode(podcastID: show.id, title: "C1", audioURL: URL(string: "https://example.invalid/c.wav"))
        let first = try await model.appendPreviewEpisode(preview, from: show.asLegacyPodcast())
        guard case .appended(let id) = first else { return XCTFail("Expected committed append") }
        let repeated = try await model.appendPreviewEpisode(preview, from: show.asLegacyPodcast())
        XCTAssertEqual(repeated, .alreadyQueued(id))
        await waitForQueueCount(model, toEqual: 1)
        XCTAssertEqual(model.queueEpisodeIDs, [id])
        XCTAssertNil(model.playback?.currentEpisode)
        XCTAssertTrue(model.podcasts.isEmpty)
        await model.refreshAll()
        XCTAssertEqual(requests.count, 0)
        let downloads = try await model.readyStore?.downloads()
        XCTAssertEqual(downloads?.count, 0)
    }

    // MARK: - Fixtures

    private nonisolated static func feedXML(episodeCount: Int, titlePrefix: String = "Episode", newFeedURL: URL? = nil) -> Data {
        let move = newFeedURL.map { "<itunes:new-feed-url>\($0.absoluteString)</itunes:new-feed-url>" } ?? ""
        let items = (1...episodeCount).map { index in
            """
            <item>
              <title>\(titlePrefix) \(index)</title>
              <enclosure url="https://example.com/audio/\(index).mp3" length="1000" type="audio/mpeg"/>
              <pubDate>Mon, 0\(min(index, 9)) Jan 2024 00:00:00 GMT</pubDate>
            </item>
            """
        }.joined()
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
          <title>Sample Show</title>
          \(move)
          <description>A sample show for tests</description>
          \(items)
        </channel></rss>
        """
        return Data(xml.utf8)
    }
}

/// Locked because the fake network delivers on URLSession's own queue.
private nonisolated final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    nonisolated func record() { lock.lock(); defer { lock.unlock() }; value += 1 }
    nonisolated var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private nonisolated final class SentHeaders: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String?] = []

    nonisolated func record(_ value: String?) { lock.lock(); defer { lock.unlock() }; sent.append(value) }
    nonisolated var values: [String?] { lock.lock(); defer { lock.unlock() }; return sent }
}

/// Allows a test to deliver a network response exactly after a separate assertion.
final class HeldRefreshResponse: @unchecked Sendable {
    private let lock = NSLock()
    private var delivery: (@Sendable () -> Void)?
    private var released = false

    func hold(_ delivery: @escaping @Sendable () -> Void) {
        lock.lock()
        if released {
            lock.unlock()
            delivery()
        } else {
            self.delivery = delivery
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        released = true
        let pending = delivery
        delivery = nil
        lock.unlock()
        pending?()
    }
}

/// Minimal `URLProtocol` stub: every request is answered by the current `handler` instead of
/// reaching the network.
final class LibraryStubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case ok(Data, headers: [String: String] = [:])
        case httpError(statusCode: Int)
        case heldHTTPError(HeldRefreshResponse)
    }

    private final class HandlerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (@Sendable (URLRequest) -> Response)?
        func get() -> (@Sendable (URLRequest) -> Response)? { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ newValue: (@Sendable (URLRequest) -> Response)?) { lock.lock(); value = newValue; lock.unlock() }
    }

    private static let box = HandlerBox()
    static var handler: (@Sendable (URLRequest) -> Response)? {
        get { box.get() }
        set { box.set(newValue) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = Self.handler?(request) ?? .httpError(statusCode: 404)
        let url = request.url ?? URL(string: "https://example.com")!

        switch response {
        case .ok(let data, let headers):
            let httpResponse = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .httpError(let statusCode):
            finishWithHTTPError(statusCode, url: url)
        case .heldHTTPError(let gate):
            gate.hold { [weak self] in self?.finishWithHTTPError(504, url: url) }
        }
    }

    private func finishWithHTTPError(_ statusCode: Int, url: URL) {
        let httpResponse = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
