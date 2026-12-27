import Foundation
import Testing
@testable import JimmyKit

/// Two or more libraries sharing one iCloud value, as devices do.
@Suite("iCloud sync") struct StoreSyncTests {
    /// iCloud as seen by every device at once. A device that is offline keeps its own.
    final class Cloud {
        var data: Data?
    }

    final class Device {
        let store: Store
        var loaded: UUID?
        var isPlaying = false

        init() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = try Store(path: directory.appendingPathComponent("jimmy.db").path)
        }

        /// Syncs, and follows and unfollows what it says to, until there is nothing left to do.
        @discardableResult
        func sync(_ cloud: Cloud, at time: Double, feeds: [ParsedFeed.Sample] = []) async throws -> SyncResult {
            var last = SyncResult()
            for _ in 0..<5 {
                last = try await store.sync(with: cloud.data, loadedEpisodeID: loaded, isPlaying: isPlaying, now: date(time))
                if let upload = last.upload { cloud.data = upload }
                var isDone = last.showsToUnfollow.isEmpty
                for id in last.showsToUnfollow { try await store.unsubscribe(id) }
                for url in last.showsToFollow {
                    guard let feed = feeds.first(where: { $0.url == url }) else { continue }
                    _ = try await store.subscribe(feedURL: url, parsed: feed.parsed)
                    isDone = false
                }
                if isDone { break }
            }
            return last
        }

        func follow(_ feed: ParsedFeed.Sample) async throws -> UUID {
            try await store.subscribe(feedURL: feed.url, parsed: feed.parsed).id
        }

        func id(_ title: String) async throws -> UUID {
            try #require(try await store.allEpisodes().first { $0.title == title }?.id, "\(title) isn't here")
        }

        func queue() async throws -> [String] { try await store.queue().map(\.title) }
        func follows() async throws -> [String] { try await store.podcasts().map(\.title) }

        func add(_ title: String, at position: Int = .max) async throws {
            try await store.enqueue(try await id(title), at: position == .max ? 1_000 : position)
        }

        func listen(_ title: String, to seconds: Double, finished: Bool = false, at time: Double) async throws {
            try await store.saveProgress(Progress(episodeID: try await id(title), position: seconds, isFinished: finished, updatedAt: date(time)))
        }

        func place(_ title: String) async throws -> Double? { try await store.progress(for: try await id(title))?.position }
        func isPlayed(_ title: String) async throws -> Bool { try await store.progress(for: try await id(title))?.isFinished == true }
    }

    static func date(_ time: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + time) }

    let news = ParsedFeed.Sample("News", ["n1", "n2", "n3", "n4"])
    let talk = ParsedFeed.Sample("Talk", ["t1", "t2"])
    var feeds: [ParsedFeed.Sample] { [news, talk] }

    /// A phone with a library, and a second device that got all of it.
    private func pair() async throws -> (Device, Device, Cloud) {
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        _ = try await phone.follow(news)
        for title in ["n1", "n2", "n3"] { try await phone.add(title) }
        try await phone.listen("n1", to: 600, at: 1)
        try await phone.sync(cloud, at: 2)
        try await pad.sync(cloud, at: 3, feeds: feeds)
        try await phone.sync(cloud, at: 4)
        return (phone, pad, cloud)
    }

    @Test func aNewDeviceGetsTheWholeLibrary() async throws {
        let (phone, pad, cloud) = try await pair()
        #expect(try await pad.follows() == ["News"])
        #expect(try await pad.queue() == ["n1", "n2", "n3"])
        #expect(try await pad.place("n1") == 600)
        #expect(try await phone.queue() == ["n1", "n2", "n3"])
        #expect(try await phone.sync(cloud, at: 5).upload == nil)
        #expect(try await pad.sync(cloud, at: 6).upload == nil)
    }

    @Test func listeningGoesBothWays() async throws {
        let (phone, pad, cloud) = try await pair()
        try await pad.listen("n1", to: 900, at: 10)
        try await pad.sync(cloud, at: 11)
        try await phone.sync(cloud, at: 12)
        #expect(try await phone.place("n1") == 900)

        try await phone.listen("n1", to: 200, at: 20)
        try await phone.sync(cloud, at: 21)
        try await pad.sync(cloud, at: 22)
        #expect(try await pad.place("n1") == 200, "Going back is a change too")
    }

    @Test func openingAnEpisodeWithoutListeningChangesNothing() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.listen("n1", to: 1500, at: 10)
        try await phone.sync(cloud, at: 11)
        // The app saves the restored position again when it goes to the background.
        try await pad.listen("n1", to: 600, at: 50)
        try await pad.sync(cloud, at: 51)
        try await phone.sync(cloud, at: 52)
        #expect(try await phone.place("n1") == 1500)
        #expect(try await pad.place("n1") == 1500)
    }

    @Test func playedAndUnplayedMarksSync() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.store.markPlayed(try await phone.id("n2"))
        try await phone.sync(cloud, at: 1_000_000_000)
        try await pad.sync(cloud, at: 1_000_000_001)
        #expect(try await pad.isPlayed("n2"))
        try await pad.store.saveProgress(Progress(episodeID: try await pad.id("n2"), position: 0, isFinished: false, updatedAt: Self.date(1_000_000_010)))
        try await pad.sync(cloud, at: 1_000_000_011)
        try await phone.sync(cloud, at: 1_000_000_012)
        #expect(try await !phone.isPlayed("n2"))
    }

    @Test func queueChangesOnBothDevicesAreBothKept() async throws {
        let (phone, pad, cloud) = try await pair()
        // Both offline.
        try await phone.add("n4", at: 1)
        try await pad.store.dequeue(try await pad.id("n2"))
        try await phone.sync(cloud, at: 10)
        try await pad.sync(cloud, at: 11)
        try await phone.sync(cloud, at: 12)
        #expect(try await phone.queue() == ["n4", "n1", "n3"])
        #expect(try await pad.queue() == ["n4", "n1", "n3"])
    }

    @Test func theLatestOrderWins() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.store.moveInQueue(try await phone.id("n3"), to: 1)
        try await phone.sync(cloud, at: 10)
        try await pad.store.moveInQueue(try await pad.id("n2"), to: 1)
        try await pad.sync(cloud, at: 11)
        try await phone.sync(cloud, at: 12)
        #expect(try await phone.queue() == ["n2", "n1", "n3"])
        #expect(try await pad.queue() == ["n2", "n1", "n3"])
    }

    @Test func aRemovedEpisodeCanBeQueuedAgain() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.store.dequeue(try await phone.id("n1"))
        try await phone.sync(cloud, at: 10)
        try await pad.sync(cloud, at: 11)
        #expect(try await pad.queue() == ["n2", "n3"])
        try await pad.add("n1")
        try await pad.sync(cloud, at: 12)
        try await phone.sync(cloud, at: 13)
        #expect(try await phone.queue() == ["n2", "n3", "n1"])
    }

    @Test func followingAndUnfollowingSync() async throws {
        let (phone, pad, cloud) = try await pair()
        _ = try await pad.follow(talk)
        try await pad.sync(cloud, at: 10, feeds: feeds)
        try await phone.sync(cloud, at: 11, feeds: feeds)
        #expect(try await phone.follows() == ["News", "Talk"])

        let show = try #require(try await phone.store.podcasts().first { $0.title == "News" })
        try await phone.store.unsubscribe(show.id)
        try await phone.sync(cloud, at: 20, feeds: feeds)
        try await pad.sync(cloud, at: 21, feeds: feeds)
        #expect(try await pad.follows() == ["Talk"])
        #expect(try await pad.queue().isEmpty)

        _ = try await phone.follow(news)
        try await phone.sync(cloud, at: 30, feeds: feeds)
        try await pad.sync(cloud, at: 31, feeds: feeds)
        #expect(try await pad.follows() == ["News", "Talk"])
        #expect(try await phone.place("n1") == 600, "Its place comes back too")
    }

    @Test func aShowThatCouldNotBeReadIsNotTakenForAnUnfollow() async throws {
        let (phone, pad, cloud) = try await pair()
        _ = try await phone.follow(talk)
        try await phone.sync(cloud, at: 10)
        // The feed fails on the other device, again and again.
        for time in 11..<14 { try await pad.sync(cloud, at: Double(time)) }
        try await phone.sync(cloud, at: 20)
        #expect(try await phone.follows() == ["News", "Talk"])
        try await pad.sync(cloud, at: 21, feeds: feeds)
        #expect(try await pad.follows() == ["News", "Talk"])
    }

    @Test func twoLibrariesThatNeverMetAreJoined() async throws {
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        _ = try await phone.follow(news)
        try await phone.add("n1")
        try await phone.listen("n1", to: 900, at: 1)
        try await phone.listen("n2", to: 50, at: 9)
        _ = try await pad.follow(news)
        _ = try await pad.follow(talk)
        for title in ["t1", "n1"] { try await pad.add(title) }
        try await pad.listen("n1", to: 100, at: 8)
        try await pad.listen("n2", to: 700, at: 2)

        try await phone.sync(cloud, at: 10, feeds: feeds)
        try await pad.sync(cloud, at: 11, feeds: feeds)
        try await phone.sync(cloud, at: 12, feeds: feeds)
        for device in [phone, pad] {
            #expect(try await device.follows() == ["News", "Talk"])
            #expect(Set(try await device.queue()) == ["n1", "t1"])
            #expect(try await device.place("n1") == 900)
            #expect(try await device.place("n2") == 700)
        }
        #expect(try await phone.queue() == pad.queue())
    }

    @Test func aWriteThatReplacesAnotherLosesNothing() async throws {
        let (phone, pad, cloud) = try await pair()
        let before = cloud.data
        try await phone.add("n4")
        try await phone.sync(cloud, at: 10)
        // The second device wrote without having read the first one's change.
        cloud.data = before
        try await pad.listen("n2", to: 300, at: 11)
        try await pad.sync(cloud, at: 11)
        try await phone.sync(cloud, at: 12)
        try await pad.sync(cloud, at: 13)
        #expect(try await phone.place("n2") == 300)
        #expect(try await pad.queue() == ["n1", "n2", "n3", "n4"])
    }

    @Test func aResetLibraryComesBackInsteadOfEmptyingTheOthers() async throws {
        let (phone, _, cloud) = try await pair()
        let reset = try Device()
        try await reset.sync(cloud, at: 10, feeds: feeds)
        try await phone.sync(cloud, at: 11)
        #expect(try await phone.follows() == ["News"])
        #expect(try await reset.follows() == ["News"])
        #expect(try await reset.queue() == ["n1", "n2", "n3"])
    }

    @Test func thePlayingEpisodeStaysPutAndAPausedOneMoves() async throws {
        let (phone, pad, cloud) = try await pair()
        pad.loaded = try await pad.id("n1")
        pad.isPlaying = true
        try await phone.listen("n1", to: 1500, at: 10)
        try await phone.sync(cloud, at: 11)
        #expect(try await pad.sync(cloud, at: 12).loadedEpisodeProgress == nil)
        #expect(try await pad.place("n1") == 600)

        pad.isPlaying = false
        #expect(try await pad.sync(cloud, at: 13).loadedEpisodeProgress?.position == 1500)
        #expect(try await pad.place("n1") == 1500)
    }

    @Test func thePlayingEpisodeStaysQueuedUntilItStops() async throws {
        let (phone, pad, cloud) = try await pair()
        pad.loaded = try await pad.id("n1")
        pad.isPlaying = true
        try await phone.store.dequeue(try await phone.id("n1"))
        try await phone.sync(cloud, at: 10)
        try await pad.sync(cloud, at: 11)
        #expect(try await pad.queue() == ["n1", "n2", "n3"])
        pad.isPlaying = false
        try await pad.sync(cloud, at: 12)
        #expect(try await pad.queue() == ["n2", "n3"])
        try await phone.sync(cloud, at: 13)
        #expect(try await phone.queue() == ["n2", "n3"])
    }

    @Test func anEpisodeQueuedFromAnUnfollowedShowIsAskedFor() async throws {
        let (phone, pad, cloud) = try await pair()
        let podcast = Podcast(title: "Talk", cleanTitle: "Talk", author: "", feedURL: talk.url)
        _ = try await phone.store.appendPreviewEpisode(talk.parsed.episodes[1], from: podcast, guid: "t2")
        try await phone.sync(cloud, at: 10)
        #expect(try await pad.sync(cloud, at: 11).feedsWithQueuedEpisodes == [talk.url])
        #expect(try await pad.follows() == ["News"])
        let wanted = try await pad.store.missingQueuedEpisodes(in: talk.parsed.episodes, of: talk.url, guids: talk.parsed.uniqueGUIDs)
        #expect(wanted.map(\.title) == ["t2"])
        _ = try await pad.store.appendPreviewEpisode(wanted[0], from: podcast, guid: "t2")
        try await pad.sync(cloud, at: 12)
        #expect(try await pad.queue() == ["n1", "n2", "n3", "t2"])
        try await phone.sync(cloud, at: 13)
        #expect(try await phone.sync(cloud, at: 14).upload == nil)
    }

    @Test func anEpisodeThatArrivesLaterTakesItsPlace() async throws {
        let (phone, pad, cloud) = try await pair()
        let longer = ParsedFeed.Sample("News", ["n1", "n2", "n3", "n4", "n5"])
        let podcast = try #require(try await phone.store.podcasts().first)
        func refresh(_ device: Device) async throws -> [UUID] {
            try await device.store.apply(FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(longer.parsed, etag: nil, lastModified: nil))))
        }
        _ = try await refresh(phone)
        try await phone.add("n5", at: 2)
        try await phone.listen("n4", to: 0, finished: true, at: 9)
        try await phone.sync(cloud, at: 10)
        try await pad.sync(cloud, at: 11)
        #expect(try await pad.queue() == ["n1", "n2", "n3"])
        try await phone.store.dequeue(try await phone.id("n2"))
        try await phone.sync(cloud, at: 12)

        let new = try await refresh(pad)
        try await pad.sync(cloud, at: 13)
        #expect(try await pad.queue() == ["n1", "n5", "n3"])
        #expect(try await pad.store.episodesDoneElsewhere(new).isEmpty)
        #expect(try await pad.store.episodesDoneElsewhere([try await pad.id("n2"), try await pad.id("n4")]).count == 2)
    }

    /// The phone used the copy at the old address. The pad removes its own before the first sync.
    @Test func aRemovedCopyStillGetsWhatAnotherDeviceDidWithIt() async throws {
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        let date = Self.date(0), feedURL = URL(string: "https://example.com/copies.xml")!
        let current = Episode(title: "Copy", audioURL: URL(string: "https://example.com/new.mp3"), publishedDate: date)
        let feed = ParsedFeed(podcast: .init(title: "Copies"), episodes: [current], publisherItemGUIDs: ["g"])
        var shows: [Podcast] = []
        for device in [phone, pad] {
            let show = try await device.store.subscribe(feedURL: feedURL, parsed: feed)
            let old = Episode(podcastID: show.id, title: "Copy", audioURL: URL(string: "https://example.com/old.mp3"), publishedDate: date)
            try await device.store.pool.write { db in try old.insert(db) }
            if device === phone {
                try await phone.store.enqueue(old.id, at: 1)
                try await phone.store.saveProgress(Progress(episodeID: old.id, position: 600, updatedAt: Self.date(1)))
            }
            shows.append(show)
        }
        try await phone.sync(cloud, at: 2)
        _ = try await pad.store.apply(.init(podcastID: shows[1].id, result: .success(.updated(feed, etag: nil, lastModified: nil))))
        #expect(try await pad.store.allEpisodes().count == 1)
        try await pad.sync(cloud, at: 3)
        #expect(try await pad.queue() == ["Copy"])
        #expect(try await pad.place("Copy") == 600)
        #expect(try await pad.sync(cloud, at: 4).upload == nil)

        _ = try await phone.store.apply(.init(podcastID: shows[0].id, result: .success(.updated(feed, etag: nil, lastModified: nil))))
        try await phone.sync(cloud, at: 5)
        try await pad.sync(cloud, at: 6)
        for device in [phone, pad] {
            #expect(try await device.queue() == ["Copy"])
            #expect(try await device.place("Copy") == 600)
        }
        try await pad.listen("Copy", to: 900, at: 10)
        try await pad.sync(cloud, at: 11)
        try await phone.sync(cloud, at: 12)
        #expect(try await phone.place("Copy") == 900)
        for (index, (from, to)) in [(phone, pad), (pad, phone)].enumerated() {
            let time = 20 + Double(index) * 10
            try await from.listen("Copy", to: 0, finished: true, at: time)
            try await from.store.enqueue(try await from.id("Copy"), at: 1)
            try await from.sync(cloud, at: time + 1)
            try await to.sync(cloud, at: time + 2)
            #expect(try await to.isPlayed("Copy"))
            #expect(try await to.queue() == ["Copy"])
            try await from.listen("Copy", to: 0, at: time + 3)
            try await from.store.dequeue(try await from.id("Copy"))
            try await from.sync(cloud, at: time + 4)
            try await to.sync(cloud, at: time + 5)
            #expect(try await !to.isPlayed("Copy"))
            #expect(try await to.queue().isEmpty)
        }
    }

    @Test func anAddressOnlyDeviceCanStillSyncWithTheRetainedCopyThatKnewTheGUID() async throws {
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        let date = Self.date(0)
        let feedURL = try #require(URL(string: "https://example.com/copies.xml"))
        let previousURL = try #require(URL(string: "https://example.com/previous.mp3"))
        let currentURL = try #require(URL(string: "https://example.com/current.mp3"))
        let previous = Episode(title: "Copy", audioURL: previousURL, publishedDate: date)
        let show = try await phone.store.subscribe(feedURL: feedURL, parsed: ParsedFeed(
            podcast: .init(title: "Copies"), episodes: [previous], publisherItemGUIDs: ["g"]
        ))
        _ = try await pad.store.subscribe(feedURL: feedURL, parsed: ParsedFeed(
            podcast: .init(title: "Copies"), episodes: [previous], publisherItemGUIDs: [nil]
        ))
        let retained = try await phone.id("Copy")
        let duplicate = Episode(podcastID: show.id, title: "Copy", audioURL: currentURL, publishedDate: date)
        try await phone.store.pool.write { db in try duplicate.insert(db) }
        try await phone.store.saveDownload(Download(episodeID: retained, relativePath: "Downloads/copy.mp3", state: .done))
        try await phone.store.saveProgress(Progress(episodeID: retained, position: 700, updatedAt: Self.date(4)))

        try await pad.add("Copy")
        try await pad.listen("Copy", to: 200, at: 1)
        try await pad.sync(cloud, at: 2)

        let current = Episode(title: "Copy", audioURL: currentURL, publishedDate: date)
        let refreshed = ParsedFeed(podcast: .init(title: "Copies"), episodes: [current], publisherItemGUIDs: ["g"])
        _ = try await phone.store.apply(.init(podcastID: show.id, result: .success(.updated(refreshed, etag: nil, lastModified: nil))))
        #expect(try await phone.store.allEpisodes().map(\.id) == [retained])
        #expect(try await phone.store.episode(id: retained)?.audioURL == currentURL)
        #expect(try await phone.store.downloads().map(\.episodeID) == [retained])
        try await phone.sync(cloud, at: 5)
        #expect(try await phone.queue() == ["Copy"])
        #expect(try await phone.place("Copy") == 700, "An older address-only position must not roll back newer listening")

        try await pad.listen("Copy", to: 900, at: 10)
        try await pad.sync(cloud, at: 11)
        try await phone.sync(cloud, at: 12)
        #expect(try await phone.place("Copy") == 900, "Later listening from a client that only knows the old address is applied")
    }

    /// Played before the copies were joined, so the document knew it only by the old address.
    @Test func unplayedAfterTheCopiesWereJoinedSyncs() async throws {
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        let date = Self.date(0), feedURL = URL(string: "https://example.com/copies.xml")!
        let current = Episode(title: "Copy", audioURL: URL(string: "https://example.com/new.mp3"), publishedDate: date)
        let feed = ParsedFeed(podcast: .init(title: "Copies"), episodes: [current], publisherItemGUIDs: ["g"])
        var shows: [UUID] = []
        for device in [phone, pad] {
            let show = try await device.store.subscribe(feedURL: feedURL, parsed: feed)
            let old = Episode(podcastID: show.id, title: "Copy", audioURL: URL(string: "https://example.com/old.mp3"), publishedDate: date)
            try await device.store.pool.write { db in try old.insert(db) }
            if device === phone {
                try await phone.store.saveProgress(Progress(episodeID: old.id, position: 0, isFinished: true, updatedAt: Self.date(1)))
            }
            shows.append(show.id)
        }
        try await phone.sync(cloud, at: 2)
        for (device, show) in zip([phone, pad], shows) {
            _ = try await device.store.apply(.init(podcastID: show, result: .success(.updated(feed, etag: nil, lastModified: nil))))
            try await device.sync(cloud, at: 3)
            #expect(try await device.isPlayed("Copy"))
        }
        try await phone.listen("Copy", to: 0, at: 10)
        try await phone.sync(cloud, at: 11)
        try await pad.sync(cloud, at: 12)
        #expect(try await !pad.isPlayed("Copy"))
        #expect(try await phone.sync(cloud, at: 13).upload == nil)
        #expect(try await pad.sync(cloud, at: 14).upload == nil)
    }

    /// Unplayed and removed from the Queue under the old address, later than what was done with the current one.
    @Test(arguments: [true, false]) func aRemovedCopyUndoesNothing(onSameDevice: Bool) async throws {
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        let date = Self.date(0), feedURL = URL(string: "https://example.com/copies.xml")!
        let current = Episode(title: "Copy", audioURL: URL(string: "https://example.com/new.mp3"), publishedDate: date)
        let feed = ParsedFeed(podcast: .init(title: "Copies"), episodes: [current], publisherItemGUIDs: ["g"])
        var ids: [ObjectIdentifier: (show: UUID, old: UUID, new: UUID)] = [:]
        for device in [phone, pad] {
            let show = try await device.store.subscribe(feedURL: feedURL, parsed: feed)
            let new = try await device.id("Copy")
            let old = Episode(podcastID: show.id, title: "Copy", audioURL: URL(string: "https://example.com/old.mp3"), publishedDate: date)
            try await device.store.pool.write { db in try old.insert(db) }
            ids[ObjectIdentifier(device)] = (show.id, old.id, new)
        }
        let here = try #require(ids[ObjectIdentifier(phone)])
        try await phone.store.saveProgress(Progress(episodeID: here.new, position: 900, updatedAt: Self.date(1)))
        try await phone.store.enqueue(here.new, at: 1)
        try await phone.sync(cloud, at: 2)

        let other = onSameDevice ? phone : pad
        let old = try #require(ids[ObjectIdentifier(other)]).old
        try await other.store.enqueue(old, at: 1)
        try await other.store.saveProgress(Progress(episodeID: old, position: 0, isFinished: true, updatedAt: Self.date(10)))
        try await other.sync(cloud, at: 11)
        try await other.store.dequeue(old)
        try await other.store.saveProgress(Progress(episodeID: old, position: 0, updatedAt: Self.date(12)))
        try await other.sync(cloud, at: 13)

        // Its copy here is unused, or was never touched.
        _ = try await phone.store.apply(.init(podcastID: here.show, result: .success(.updated(feed, etag: nil, lastModified: nil))))
        #expect(try await phone.store.allEpisodes().map(\.id) == [here.new])
        for time in [20.0, 21] {
            try await phone.sync(cloud, at: time)
            #expect(try await phone.place("Copy") == 900)
            #expect(try await phone.queue() == ["Copy"])
        }
        #expect(try await phone.sync(cloud, at: 22).upload == nil)
    }

    @Test func aMovedFeedIsTheSameShow() async throws {
        let (phone, pad, cloud) = try await pair()
        let newURL = try #require(URL(string: "https://new.example.com/news"))
        let podcast = try #require(try await phone.store.podcasts().first)
        var outcome = FeedRefreshOutcome(podcastID: podcast.id, result: .success(.updated(news.parsed, etag: nil, lastModified: nil)))
        outcome.movedTo = newURL
        _ = try await phone.store.apply(outcome)
        try await phone.listen("n3", to: 77, at: 9)
        try await phone.sync(cloud, at: 10)
        let result = try await pad.sync(cloud, at: 11)
        #expect(result.showsToFollow.isEmpty && result.showsToUnfollow.isEmpty)
        #expect(try await pad.place("n3") == 77)
        #expect(try await pad.queue() == ["n1", "n2", "n3"])
        try await phone.sync(cloud, at: 12)
        #expect(try await phone.sync(cloud, at: 13).upload == nil)
        #expect(try await pad.sync(cloud, at: 14).upload == nil)
        let third = try Device()
        #expect(try await third.sync(cloud, at: 15).showsToFollow == [newURL])
    }

    @Test func importedAudioStaysOnItsDevice() async throws {
        let (phone, pad, cloud) = try await pair()
        let url = try #require(URL(string: "jimmy-local://imported-audio"))
        let local = Podcast(title: "Imported", cleanTitle: "Imported", author: "", feedURL: url)
        let episode = Episode(podcastID: local.id, title: "Voice memo", audioURL: URL(string: "a.m4a"))
        try await phone.store.addLocalEpisode(episode, to: local)
        try await phone.store.enqueue(episode.id, at: 2)
        try await pad.add("n4")
        try await pad.sync(cloud, at: 10)
        let result = try await phone.sync(cloud, at: 11)
        #expect(result.showsToUnfollow.isEmpty)
        #expect(try await phone.queue() == ["n1", "Voice memo", "n2", "n3", "n4"])
        #expect(try await pad.sync(cloud, at: 12).showsToFollow.isEmpty)
        #expect(try await pad.queue() == ["n1", "n2", "n3", "n4"])
    }

    @Test func aClockThatIsAheadDoesNotWinForever() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.store.dequeue(try await phone.id("n2"))
        try await phone.sync(cloud, at: 1_000_000)
        try await pad.sync(cloud, at: 20)
        try await pad.add("n2")
        try await pad.sync(cloud, at: 21)
        try await phone.sync(cloud, at: 1_000_001)
        #expect(try await phone.queue() == ["n1", "n3", "n2"])
    }

    @Test func whatARefreshQueuesNeverBeatsAnotherDevice() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.add("n4")
        try await phone.store.moveInQueue(try await phone.id("n3"), to: 1)
        try await phone.sync(cloud, at: 10)
        try await phone.store.dequeue(try await phone.id("n4"))
        try await phone.sync(cloud, at: 11)
        // This one hasn't heard of any of it.
        try await pad.store.enqueueAutomatically(try await pad.id("n4"))
        try await pad.sync(cloud, at: 12)
        try await phone.sync(cloud, at: 13)
        #expect(try await phone.queue() == ["n3", "n1", "n2"])
        #expect(try await pad.queue() == ["n3", "n1", "n2"])
    }

    @Test func whatARefreshQueuesReachesTheOthers() async throws {
        let (phone, pad, cloud) = try await pair()
        try await pad.store.enqueueAutomatically(try await pad.id("n4"))
        try await pad.sync(cloud, at: 12)
        try await phone.sync(cloud, at: 13)
        #expect(try await phone.queue() == ["n1", "n2", "n3", "n4"])
    }

    @Test func turningSyncOnKeepsAQueueThatRefreshesFilled() async throws {
        let (phone, cloud) = (try Device(), Cloud())
        let titles = (0..<8).map { "b\($0)" }
        _ = try await phone.follow(ParsedFeed.Sample("Big", titles))
        for title in titles { try await phone.store.enqueueAutomatically(try await phone.id(title)) }
        try await phone.sync(cloud, at: 1)
        #expect(try await phone.queue() == titles)
    }

    @Test func movingWhatARefreshQueuedIsTheListenersChoice() async throws {
        let (phone, pad, cloud) = try await pair()
        try await pad.store.enqueueAutomatically(try await pad.id("n4"))
        try await pad.store.moveInQueue(try await pad.id("n4"), to: 1)
        try await pad.sync(cloud, at: 20)
        try await phone.sync(cloud, at: 21)
        #expect(try await pad.queue() == ["n4", "n1", "n2", "n3"])
        #expect(try await phone.queue() == ["n4", "n1", "n2", "n3"])
    }

    @Test func queueingAgainWhatAnotherDeviceRemovedKeepsIt() async throws {
        let (phone, pad, cloud) = try await pair()
        try await phone.add("n4")
        try await phone.sync(cloud, at: 10)
        try await phone.store.dequeue(try await phone.id("n4"))
        try await phone.sync(cloud, at: 11)
        try await pad.store.enqueueAutomatically(try await pad.id("n4"))
        try await pad.store.dequeue(try await pad.id("n4"))
        try await pad.add("n4", at: 1)
        try await pad.sync(cloud, at: 20)
        #expect(try await pad.queue() == ["n4", "n1", "n2", "n3"])
    }

    @Test func removingADuplicateShowKeepsTheOther() async throws {
        let (phone, pad, cloud) = try await pair()
        let moved = try #require(URL(string: "https://new.example.com/news"))
        let copy = try await pad.store.subscribe(feedURL: moved, parsed: ParsedFeed(podcast: .init(title: "News"), episodes: []))
        var outcome = FeedRefreshOutcome(podcastID: try #require(try await phone.store.podcasts().first).id,
                                         result: .success(.updated(news.parsed, etag: nil, lastModified: nil)))
        outcome.movedTo = moved
        _ = try await phone.store.apply(outcome)
        try await phone.sync(cloud, at: 10)
        try await pad.sync(cloud, at: 11)
        try await pad.store.unsubscribe(copy.id)
        try await pad.sync(cloud, at: 12)
        try await phone.sync(cloud, at: 13)
        #expect(try await phone.follows() == ["News"])
        #expect(try await pad.follows() == ["News"])
        #expect(try await phone.queue() == ["n1", "n2", "n3"])
    }

    @Test func clearingALongQueueClearsItEverywhere() async throws {
        let long = ParsedFeed.Sample("Long", (0..<700).map { "l\($0)" })
        let (phone, pad, cloud) = (try Device(), try Device(), Cloud())
        _ = try await phone.follow(long)
        let ids = try await phone.store.allEpisodes().map(\.id)
        for id in ids { try await phone.store.enqueueAutomatically(id) }
        try await phone.sync(cloud, at: 1)
        try await pad.sync(cloud, at: 2, feeds: [long])
        #expect(try await pad.queue().count == 700)
        try await phone.store.dequeue(ids)
        try await phone.sync(cloud, at: 3)
        try await pad.sync(cloud, at: 4)
        try await phone.sync(cloud, at: 5)
        #expect(try await pad.queue().isEmpty)
        #expect(try await phone.queue().isEmpty)
    }

    @Test func anOldBackupDoesNotUndoLaterListening() async throws {
        let (phone, pad, cloud) = try await pair()
        let old = try #require(try await phone.store.progress(for: try await phone.id("n1")))
        try await phone.listen("n1", to: 0, finished: true, at: 50)
        try await phone.sync(cloud, at: 51)
        try await phone.store.restore(podcasts: [], episodes: [], progress: [old], bookmarks: [])
        try await phone.sync(cloud, at: 60)
        try await pad.sync(cloud, at: 61)
        #expect(try await phone.isPlayed("n1"))
        #expect(try await pad.isPlayed("n1"))
    }

    @Test func thePlayingPlaceIsHeldUntilItIsDue() async throws {
        let (phone, _, cloud) = try await pair()
        let id = try await phone.id("n1")
        try await phone.listen("n1", to: 700, at: 10)
        #expect(try await phone.store.sync(with: cloud.data, loadedEpisodeID: id, isPlaying: true, savesPlayingPlace: false, now: Self.date(11)).upload == nil)
        #expect(try await phone.place("n1") == 700)
        #expect(try await phone.store.sync(with: cloud.data, loadedEpisodeID: id, isPlaying: true, now: Self.date(12)).upload != nil)
    }

    @Test func impossiblePlacesAreHarmless() async throws {
        let (phone, _, cloud) = try await pair()
        try await phone.listen("n2", to: .infinity, at: 5)
        try await phone.sync(cloud, at: 6)
        var document = try SyncDocument(data: try #require(cloud.data))
        for id in document.positions.keys { document.positions[id]?.seconds = 9e18 }
        let huge = try document.written().data
        #expect(try SyncDocument(data: huge).positions.values.allSatisfy { $0.seconds <= 1e9 })
    }

    @Test func dataFromALaterVersionIsLeftAlone() async throws {
        let device = try Device()
        let data = try (Data(#"{"v":2,"other":true}"#.utf8) as NSData).compressed(using: .zlib) as Data
        await #expect(throws: SyncDocument.DataError.self) { try await device.store.sync(with: data) }
        // What can't be read at all is replaced.
        #expect(try await device.store.sync(with: Data("junk".utf8)).upload != nil)
    }

    @Test func theDocumentSurvivesItsBytesAndStaysSmall() throws {
        var document = SyncDocument()
        document.devices = ["a", "b"]
        document.add(.init(url: "https://example.com/f?a=b", keys: ["https://example.com/f?a=b"], isFollowed: true, changedAt: 5))
        let show = document.shows[0].id
        for index in 0..<30_000 {
            let id = SyncDocument.EpisodeID(show: show, key: SyncDocument.hash("\(index)"))
            document.positions[id] = .init(seconds: Double(index), isFinished: index % 3 == 0, changedAt: 1_800_000_000_000 + Int64(index * 997))
        }
        for index in 0..<3_000 {
            let id = SyncDocument.EpisodeID(show: show, key: SyncDocument.hash("q\(index)"))
            document.queue[id] = .init(isQueued: index < 2_500, changedAt: 1_800_000_000_000 + Int64(index))
            document.queueOrder.append(id)
        }
        let written = try document.written()
        #expect(written.data.count < 600_000)
        #expect(written.document.positions.count == SyncDocument.maxPositions)
        #expect(written.document.queuedEpisodes == Array(document.queueOrder.prefix(2_000)))
        #expect(try SyncDocument(data: written.data) == written.document)
        #expect(try SyncDocument(data: written.data).written().document == written.document)
    }

    /// Whatever happens in whatever order, devices that stop changing end up the same and stop writing.
    @Test(arguments: 0..<12) func devicesAlwaysAgreeInTheEnd(seed: Int) async throws {
        var random = SeededGenerator(seed: UInt64(seed + 1))
        let cloud = Cloud()
        let devices = [try Device(), try Device(), try Device()]
        for device in devices { _ = try await device.follow(news) }
        let titles = ["n1", "n2", "n3", "n4", "t1", "t2"]
        var time = 10.0
        for _ in 0..<60 {
            time += 1
            let device = devices[Int.random(in: 0..<3, using: &random)]
            let here = Set(try await device.store.allEpisodes().map(\.title))
            let title = titles.randomElement(using: &random) ?? "n1"
            switch Int.random(in: 0..<9, using: &random) {
            case 0, 1: if here.contains(title) { try await device.add(title, at: Int.random(in: 1...4, using: &random)) }
            case 2: if here.contains(title) { try await device.store.dequeue(try await device.id(title)) }
            case 3, 4:
                if here.contains(title) {
                    try await device.listen(title, to: Double(Int.random(in: 0..<2000, using: &random)), finished: Bool.random(using: &random), at: time)
                }
            case 5:
                let feed = Bool.random(using: &random) ? news : talk
                if let show = try await device.store.podcasts().first(where: { $0.title == feed.title }) {
                    try await device.store.unsubscribe(show.id)
                } else {
                    _ = try await device.follow(feed)
                }
            default: try await device.sync(cloud, at: time, feeds: feeds)
            }
        }
        for _ in 0..<3 {
            for device in devices {
                time += 1
                try await device.sync(cloud, at: time, feeds: feeds)
            }
        }
        for device in devices { #expect(try await device.sync(cloud, at: time + 1, feeds: feeds).upload == nil) }
        let first = devices[0]
        for other in devices.dropFirst() {
            #expect(try await first.follows() == other.follows())
            #expect(try await first.queue() == other.queue())
            for title in Set(try await first.store.allEpisodes().map(\.title)) {
                #expect(try await first.isPlayed(title) == other.isPlayed(title))
                #expect(abs((try await first.place(title) ?? 0) - (try await other.place(title) ?? 0)) < 1.5)
            }
        }
    }
}

private func date(_ time: Double) -> Date { StoreSyncTests.date(time) }

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

extension ParsedFeed {
    struct Sample {
        let title: String
        let url: URL
        let parsed: ParsedFeed

        init(_ title: String, _ items: [String]) {
            self.title = title
            let url = URL(string: "https://example.com/\(title.lowercased())") ?? URL(fileURLWithPath: "/")
            self.url = url
            let body = items.enumerated().map { index, item in
                """
                <item><title>\(item)</title><guid>\(item)</guid>
                <pubDate>Mon, 0\(index + 1) Jun 2026 10:00:00 GMT</pubDate>
                <enclosure url="https://example.com/\(item).mp3" type="audio/mpeg" length="1"/></item>
                """
            }.joined()
            let xml = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>\(title)</title>\(body)</channel></rss>"
            // swiftlint:disable:next force_try
            parsed = try! FeedParser.parse(data: Data(xml.utf8), podcastID: FeedIDs.generatePodcastID(from: url), feedURL: url)
        }
    }
}
