import XCTest
@testable import JimmyKit
@testable import Jimmy

/// Two whole apps on one fake iCloud: following over a stubbed network, the player, and turning sync on and off.
/// `StoreSyncTests` covers how libraries are merged.
@MainActor
final class CloudSyncTests: XCTestCase {
    private final class FakeCloud {
        var data: Data?
        var devices: [FakeCloudValue] = []
    }

    /// One device's view of it. A write reaches the others at once, as iCloud's do after a while.
    private final class FakeCloudValue: CloudValue {
        let cloud: FakeCloud
        var handler: ((CloudEvent) -> Void)?

        init(_ cloud: FakeCloud) {
            self.cloud = cloud
            cloud.devices.append(self)
        }

        var data: Data? {
            get { cloud.data }
            set {
                cloud.data = newValue
                for device in cloud.devices where device !== self { device.handler?(.changed) }
            }
        }

        func fetch() {}
        func observe(_ handler: @escaping @MainActor (CloudEvent) -> Void) { self.handler = handler }
    }

    private var cloud = FakeCloud()
    private var values: [FakeCloudValue] = []
    private var phone: AppModel!
    private var pad: AppModel!
    private let feedURL = URL(string: "https://example.com/feed.xml")!

    override func setUp() async throws {
        cloud = FakeCloud()
        LibraryStubURLProtocol.handler = { _ in .ok(Self.feed) }
        phone = makeDevice()
        pad = makeDevice()
        UserDefaults.standard.removeObject(forKey: PrivateHPRPreview.lastEpisodeKey)
    }

    override func tearDown() async throws {
        for device in [phone, pad] { device?.cloudSync.stop() }
        (phone, pad) = (nil, nil)
        LibraryStubURLProtocol.handler = nil
        UserDefaults.standard.removeObject(forKey: PrivateHPRPreview.lastEpisodeKey)
    }

    private func makeDevice() -> AppModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        return AppModel(databasePath: AppModel.temporaryDatabasePath(),
                        feedFetcher: FeedFetcher(session: URLSession(configuration: configuration)),
                        cloudValue: FakeCloudValue(self.cloud))
    }

    private nonisolated static let feed: Data = {
        let items = (1...3).map { index in
            """
            <item><title>Episode \(index)</title><guid>e\(index)</guid><pubDate>Mon, 0\(index) Jan 2024 00:00:00 GMT</pubDate>
            <enclosure url="https://example.com/\(index).mp3" length="1" type="audio/mpeg"/></item>
            """
        }.joined()
        return Data("<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Show</title>\(items)</channel></rss>".utf8)
    }()

    private func episode(_ title: String, on device: AppModel) async throws -> JimmyKit.Episode {
        let episodes = try await XCTUnwrap(device.readyStore).allEpisodes()
        return try XCTUnwrap(episodes.first { $0.title == title }, "\(title) isn't here")
    }

    private func queue(_ device: AppModel) async throws -> [String] { try await XCTUnwrap(device.readyStore).queue().map(\.title) }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)", file: file, line: line)
    }

    /// The phone has a library, and the other device has turned sync on and got it.
    private func pair() async throws {
        _ = try await phone.subscribe(feedURL: feedURL)
        for title in ["Episode 1", "Episode 2"] { await phone.enqueue(try await episode(title, on: phone).id) }
        phone.cloudSync.start()
        pad.cloudSync.start()
        try await wait("the library arrives") { try await self.queue(self.pad) == ["Episode 1", "Episode 2"] }
    }

    func testTurningItOnBringsTheLibraryAndLaterChangesFollowByThemselves() async throws {
        try await pair()
        await pad.dequeue(try await episode("Episode 1", on: pad).id)
        await pad.enqueue(try await episode("Episode 3", on: pad).id, at: 1)
        try await wait("the queue goes back") { try await self.queue(self.phone) == ["Episode 3", "Episode 2"] }

        await phone.markPlayed(try await episode("Episode 2", on: phone).id)
        let played = try await episode("Episode 2", on: pad).id
        try await wait("the played mark arrives") { await self.pad.progress(for: played)?.isFinished == true }

        let show = try await episode("Episode 1", on: phone).podcastID
        await phone.unsubscribe(try XCTUnwrap(show))
        try await wait("the unfollow arrives") { try await XCTUnwrap(self.pad.readyStore).podcasts().isEmpty }
    }

    func testAPausedPlayerMovesToWhereTheOtherDeviceIs() async throws {
        try await pair()
        let first = try await episode("Episode 1", on: pad)
        await pad.play(first, startPlaying: false)
        let store = try XCTUnwrap(phone.readyStore)
        let id = try await episode("Episode 1", on: phone).id
        try await store.saveProgress(Progress(episodeID: id, position: 754, updatedAt: Date()))
        await phone.cloudSync.sync()
        try await wait("the player moves") { self.pad.playback?.position == 754 }

        // Leaving the app saves the place again, which must not count as listening here.
        await pad.playback?.flush()
        try await store.saveProgress(Progress(episodeID: id, position: 1200, updatedAt: Date()))
        await pad.cloudSync.sync()
        await phone.cloudSync.sync()
        try await wait("and again") { self.pad.playback?.position == 1200 }
    }

    func testAnEpisodeFinishedElsewhereLeavesThePlayerAndStaysPlayed() async throws {
        try await pair()
        let first = try await episode("Episode 1", on: pad)
        await pad.play(first, startPlaying: false)
        let id = try await episode("Episode 1", on: phone).id
        try await phone.readyStore?.saveProgress(Progress(episodeID: id, position: 0, isFinished: true, updatedAt: Date()))
        await phone.dequeue(id)
        try await wait("the player lets go") { self.pad.playback?.currentEpisode == nil }
        try await wait("it leaves the queue") { try await self.queue(self.pad) == ["Episode 2"] }
        let progress = await pad.progress(for: first.id)
        XCTAssertEqual(progress?.isFinished, true)
        XCTAssertNil(UserDefaults.standard.string(forKey: PrivateHPRPreview.lastEpisodeKey))
    }

    func testRestoringTheLastEpisodeLeavesTheQueueAlone() async throws {
        try await pair()
        UserDefaults.standard.set(true, forKey: "autoRestoreLastEpisode")
        let second = try await episode("Episode 2", on: pad)
        UserDefaults.standard.set(second.id.uuidString, forKey: PrivateHPRPreview.lastEpisodeKey)
        await pad.restoreLastEpisodeIfEnabled()
        XCTAssertEqual(pad.playback?.currentEpisode?.id, second.id)
        let queue = try await queue(pad)
        XCTAssertEqual(queue, ["Episode 1", "Episode 2"])
    }

    func testResettingOneDeviceLeavesTheOther() async throws {
        try await pair()
        await pad.cloudSync.forget()
        let podcasts = try await XCTUnwrap(pad.readyStore).podcasts()
        for podcast in podcasts { await pad.unsubscribe(podcast.id) }
        await phone.cloudSync.sync()
        let left = try await queue(phone)
        XCTAssertEqual(left, ["Episode 1", "Episode 2"])

        pad.cloudSync.start()
        try await wait("it comes back") { try await self.queue(self.pad) == ["Episode 1", "Episode 2"] }
        let followed = try await XCTUnwrap(phone.readyStore).podcasts().count
        XCTAssertEqual(followed, 1)
    }

    func testAnotherAccountUnfollowsNothing() async throws {
        try await pair()
        cloud.data = nil
        cloud.devices.first { $0.handler != nil }?.handler?(.accountChanged)
        try await wait("it is written to the new account") { self.cloud.data != nil }
        let queue = try await queue(phone)
        XCTAssertEqual(queue, ["Episode 1", "Episode 2"])
    }

    func testOffMeansNothingIsReadOrWritten() async throws {
        _ = try await phone.subscribe(feedURL: feedURL)
        await phone.cloudSync.sync()
        await phone.cloudSync.feedsWereRefreshed()
        XCTAssertNil(cloud.data)
    }
}
