import Foundation
import Testing
@testable import JimmyKit

/// `WatchSessionSync` — what the watch app shows of the phone's state, and when it asks the phone
/// for it (CK-171: a watch app launched while the phone was already playing showed "Nothing Is
/// Playing").
struct WatchSessionSyncTests {
    private let playing = WatchSessionState(
        nowPlaying: WatchNowPlaying(episodeID: UUID(), title: "Episode 1", position: 42, isPlaying: true, rate: 1),
        queue: [WatchEpisodeSummary(id: UUID(), title: "Episode 2")]
    )

    @Test func relaunchedWatchShowsTheStateThePhoneLastPublished() throws {
        var sync = WatchSessionSync()

        _ = sync.activated(isReachable: false, receivedContext: try playing.applicationContext())

        #expect(sync.state == playing)
    }

    @Test func asksThePhoneOnActivationWhenItIsReachable() {
        var sync = WatchSessionSync()

        let shouldRequest = sync.activated(isReachable: true, receivedContext: [:])

        #expect(shouldRequest)
        #expect(sync.isReachable)
    }

    @Test func asksThePhoneOnceItBecomesReachableAfterActivation() {
        var sync = WatchSessionSync()
        let requestsOnActivation = sync.activated(isReachable: false, receivedContext: [:])

        let requests = [true, true, false, true].map { sync.reachabilityChanged(to: $0) }

        #expect(!requestsOnActivation)
        #expect(requests == [true, false, false, true])
    }

    @Test func appliesPushedContextsAndReplies() throws {
        var sync = WatchSessionSync()
        _ = sync.activated(isReachable: true, receivedContext: [:])
        #expect(sync.state == nil)

        sync.receive(context: try playing.applicationContext())
        #expect(sync.state == playing)

        let paused = WatchSessionState(queue: playing.queue)
        sync.receive(stateData: try JSONEncoder().encode(paused))
        #expect(sync.state == paused)
    }

    @Test func ignoresUndecodableData() throws {
        var sync = WatchSessionSync()
        _ = sync.activated(isReachable: false, receivedContext: try playing.applicationContext())

        sync.receive(context: [WatchSessionState.contextKey: Data("not json".utf8)])
        sync.receive(stateData: Data())

        #expect(sync.state == playing)
    }
}
