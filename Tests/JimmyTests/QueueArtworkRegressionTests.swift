import UIKit
import XCTest
@testable import Jimmy

@MainActor
final class QueueArtworkRegressionTests: XCTestCase {
    func testTransientFailureRecoversOnReentryWithoutImmediateRetry() async {
        let fixture = RowFixture()
        let loader = fixture.loader()
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertNil(loader.image)
        fixture.images[fixture.episode] = fixture.episodeImage
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertNil(loader.image)
        XCTAssertEqual(fixture.counts[fixture.episode], 1)
        fixture.time += .seconds(15)
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.episodeImage)
        XCTAssertEqual(fixture.counts[fixture.episode], 2)
    }

    func testWarmMemoryCanUpgradeFallbackDuringCooldown() async {
        let fixture = RowFixture()
        fixture.images[fixture.show] = fixture.showImage
        let loader = fixture.loader()
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.showImage)
        fixture.memory[fixture.episode] = fixture.episodeImage
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.episodeImage)
        XCTAssertEqual(fixture.counts[fixture.episode], 1)
        XCTAssertEqual(fixture.counts[fixture.show], 1)
    }

    func testLateShowURLAndNewRowNeverDrawOldCover() async {
        let fixture = RowFixture()
        fixture.images[fixture.show] = fixture.showImage
        let loader = fixture.loader()
        await loader.resolve([])
        XCTAssertNil(loader.image)
        await loader.resolve([fixture.show])
        XCTAssertTrue(loader.image === fixture.showImage)
        XCTAssertNil(loader.displayImage(for: [fixture.episode]))
        await loader.resolve([fixture.episode])
        XCTAssertNil(loader.image)
    }

    func testBothCoversFailThenRecoverWhileTheRowStaysVisible() async {
        let fixture = RowFixture()
        let loader = fixture.loader()
        let candidates = [fixture.episode, fixture.show]
        // Each wait passes the time it waited; the covers come back during the first one.
        fixture.onSleep = { _ in
            fixture.images[fixture.episode] = fixture.episodeImage
            fixture.images[fixture.show] = fixture.showImage
        }
        await loader.keepResolving(candidates)
        XCTAssertTrue(loader.image === fixture.episodeImage, "the episode's own cover wins once it is back")
        XCTAssertEqual(fixture.sleeps, [.seconds(15)])
        XCTAssertEqual(fixture.counts[fixture.episode], 2)
    }

    func testAShowCoverStandsInWhileTheEpisodeCoverKeepsBeingRetriedLessOften() async {
        let fixture = RowFixture()
        fixture.images[fixture.show] = fixture.showImage
        let loader = fixture.loader()
        fixture.onSleep = { _ in
            if fixture.sleeps.count == 3 { fixture.images[fixture.episode] = fixture.episodeImage }
        }
        await loader.keepResolving([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.episodeImage)
        XCTAssertEqual(fixture.sleeps, [.seconds(15), .seconds(30), .seconds(60)])
        XCTAssertEqual(fixture.counts[fixture.show], 1, "the cover on screen isn't fetched again")
    }

    func testRetriesStopWhenTheRowLeavesOrChangesEpisode() async {
        let fixture = RowFixture()
        let loader = fixture.loader()
        let leaving = RetrySleepGate()
        fixture.retrySleepGate = leaving
        let retrying = Task { await loader.keepResolving([fixture.episode]) }
        defer {
            retrying.cancel()
            leaving.release()
        }
        guard await leaving.waitUntilEntered() else {
            XCTFail("the first retry never entered its controlled sleep")
            return
        }
        retrying.cancel()
        leaving.release()
        await retrying.value
        XCTAssertEqual(fixture.counts[fixture.episode], 1)

        let replacing = RetrySleepGate()
        fixture.retrySleepGate = replacing
        fixture.onSleep = { _ in fixture.images[fixture.episode] = fixture.episodeImage }
        let other = URL(string: "https://fixture.invalid/other.png")!
        let reused = Task { await loader.keepResolving([fixture.episode]) }
        defer {
            reused.cancel()
            replacing.release()
        }
        guard await replacing.waitUntilEntered() else {
            XCTFail("the reused row's retry never entered its controlled sleep")
            return
        }
        await loader.resolve([other])
        replacing.release()
        await reused.value
        XCTAssertNil(loader.image, "a retry for the old episode never lands on the new one")
        XCTAssertEqual(fixture.counts[fixture.episode], 1)
    }

    // MARK: - Mini player

    func testMiniPlayerOwnerAnswerOnlyCountsForTheEpisodeItWasLookedUpFor() async {
        let artwork = MiniPlayerArtwork()
        let episodeA = UUID(), episodeB = UUID()
        let aArt = URL(string: "https://fixture.invalid/a-owner.png")!
        let bArt = URL(string: "https://fixture.invalid/b-owner.png")!
        await artwork.lookUpOwner(of: episodeA) { _ in aArt }
        XCTAssertEqual(artwork.ownerArtworkURL(for: episodeA), aArt)

        // A → B → A: B's answer arrives last, after the player is back on A.
        await artwork.lookUpOwner(of: episodeB) { _ in bArt }
        XCTAssertNil(artwork.ownerArtworkURL(for: episodeA), "B's owner never draws on A")
        XCTAssertEqual(artwork.ownerArtworkURL(for: episodeB), bArt)
        await artwork.lookUpOwner(of: episodeA) { _ in aArt }
        XCTAssertEqual(artwork.ownerArtworkURL(for: episodeA), aArt)
    }

    func testMiniPlayerKeepsTheHeldCoverAfterItsLoaderMovesOn() async {
        let fixture = RowFixture()
        fixture.images[fixture.episode] = fixture.episodeImage
        let artwork = MiniPlayerArtwork(loader: fixture.loader())
        await artwork.loader.resolve([fixture.episode])
        XCTAssertTrue(artwork.image(for: [fixture.episode]) === fixture.episodeImage)

        // The player moves to B, whose cover isn't loaded; memory holds nothing for A.
        await artwork.loader.resolve([fixture.show])
        XCTAssertNil(artwork.image(for: [fixture.show]))
        XCTAssertTrue(artwork.image(for: [fixture.episode]) === fixture.episodeImage, "A stays drawn while held")
    }

    func testAHeldEpisodeCoverIsNotSwappedForItsCachedShowCover() async {
        let fixture = RowFixture()
        fixture.images[fixture.episode] = fixture.episodeImage
        let artwork = MiniPlayerArtwork(loader: fixture.loader())
        let held = [fixture.episode, fixture.show]
        await artwork.loader.resolve(held)
        XCTAssertTrue(artwork.image(for: held) === fixture.episodeImage)

        // The loader moves on; memory lost the episode cover but still has the show's.
        await artwork.loader.resolve([URL(string: "https://fixture.invalid/next.png")!])
        fixture.memory[fixture.show] = fixture.showImage
        XCTAssertTrue(artwork.image(for: held) === fixture.episodeImage)
    }

    func testMiniPlayerIgnoresAnOwnerAnswerFromACancelledLookup() async {
        let artwork = MiniPlayerArtwork()
        let episodeA = UUID(), episodeB = UUID()
        let gate = AsyncStream<Void>.makeStream()
        let stale = Task {
            await artwork.lookUpOwner(of: episodeB) { _ in
                for await _ in gate.stream { break }
                return URL(string: "https://fixture.invalid/b-owner.png")!
            }
        }
        await Task.yield()
        stale.cancel()
        gate.continuation.yield()
        await stale.value
        XCTAssertNil(artwork.ownerArtworkURL(for: episodeB))
        await artwork.lookUpOwner(of: episodeA) { _ in nil }
        XCTAssertNil(artwork.ownerArtworkURL(for: episodeA), "an unsaved episode has no stored owner")
    }

    func testRetryDelayDoublesUpToFourMinutes() {
        XCTAssertEqual((1...7).map(EpisodeArtworkLoader.retryDelay(afterFailures:)),
                       [15, 30, 60, 120, 240, 240, 240].map { .seconds($0) })
    }
}

@MainActor
private final class RowFixture {
    let episode = URL(string: "https://fixture.invalid/episode.png")!
    let show = URL(string: "https://fixture.invalid/show.png")!
    let episodeImage = UIImage()
    let showImage = UIImage()
    var time = ContinuousClock.now
    var images: [URL: UIImage] = [:]
    var memory: [URL: UIImage] = [:]
    var counts: [URL: Int] = [:]
    var sleeps: [Duration] = []
    var onSleep: (Duration) -> Void = { _ in }
    var retrySleepGate: RetrySleepGate?

    func loader() -> EpisodeArtworkLoader {
        EpisodeArtworkLoader(load: { url in self.counts[url, default: 0] += 1; return self.images[url] },
                             cached: { self.memory[$0] }, now: { self.time },
                             sleep: { duration in
                                 self.sleeps.append(duration)
                                 self.onSleep(duration)
                                 try Task.checkCancellation()
                                 if let gate = self.retrySleepGate {
                                     await gate.park()
                                 } else {
                                     await Task.yield()
                                 }
                                 try Task.checkCancellation()
                                 self.time += duration
                             })
    }
}

/// `Task.yield()` does not guarantee that the test controller runs before the retry worker.
/// This gate keeps the worker suspended until cancellation or the next episode is installed.
@MainActor
private final class RetrySleepGate {
    private var sleeper: CheckedContinuation<Void, Never>?
    private var released = false

    func park() async {
        guard !released else { return }
        await withCheckedContinuation { sleeper = $0 }
    }

    func waitUntilEntered() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while sleeper == nil && !released && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return sleeper != nil
    }

    func release() {
        released = true
        sleeper?.resume()
        sleeper = nil
    }
}
