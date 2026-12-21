import XCTest
import UIKit
@testable import Jimmy

@MainActor
final class NowPlayingArtworkRaceTests: XCTestCase {
    func testOldBackdropClearFinishingLastDoesNotClearNewEpisodeSample() async throws {
        let sharedURL = URL(string: "https://fixture.invalid/shared.png")!
        let old = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [sharedURL])
        let new = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [sharedURL])
        let newCover = UIImage()
        let wait = ArtworkGate()
        var current: (NowPlayingBackdropRequest, UIImage?)? = (old, nil)
        var sample: String? = "old"
        var cleared = false

        let finishingLast = Task {
            await old.publishAfter(expect: nil, current: { current }) {
                await wait.pause()
            } publish: { _ in
                cleared = true
                sample = nil
            }
        }
        try await wait.untilPaused()
        current = (new, newCover)
        await new.publishAfter(expect: newCover, current: { current }) {
            "new"
        } publish: { sample = $0 }
        wait.release()
        await finishingLast.value
        XCTAssertFalse(cleared)
        XCTAssertEqual(sample, "new")
    }

    func testOldClearCannotPublishWhileNewEpisodeStillWaitsForTheSameCover() async throws {
        let url = URL(string: "https://fixture.invalid/shared.png")!
        let old = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [url])
        let new = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [url])
        let wait = ArtworkGate()
        var current: (NowPlayingBackdropRequest, UIImage?)? = (old, nil)
        var clears = 0
        let finishingLast = Task {
            await old.publishAfter(expect: nil, current: { current }) {
                await wait.pause()
            } publish: { _ in clears += 1 }
        }
        try await wait.untilPaused()
        current = (new, nil)
        wait.release()
        await finishingLast.value
        XCTAssertEqual(clears, 0)
    }

    func testOldBackdropSampleFinishingLastCannotOverwriteNewEpisodeWithSharedCover() async throws {
        let url = URL(string: "https://fixture.invalid/shared.png")!
        let old = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [url])
        let new = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [url])
        let cover = UIImage()
        let wait = ArtworkGate()
        var current: (NowPlayingBackdropRequest, UIImage?)? = (old, cover)
        var samples: [String] = []

        let finishingLast = Task {
            await old.publishAfter(expect: cover, current: { current }) {
                await wait.pause()
                return "old"
            } publish: { samples.append($0) }
        }
        try await wait.untilPaused()
        current = (new, cover)
        await new.publishAfter(expect: cover, current: { current }) {
            "new"
        } publish: { samples.append($0) }
        wait.release()
        await finishingLast.value
        XCTAssertEqual(samples, ["new"])
    }

    func testStaleAndCancelledBackdropWorkCannotPublish() async throws {
        let url = URL(string: "https://fixture.invalid/episode.png")!
        let request = NowPlayingBackdropRequest(episodeID: UUID(), candidates: [url])
        let original = UIImage()
        var current: (NowPlayingBackdropRequest, UIImage?)? = (request, original)
        let lateSample = ArtworkGate()
        var writes = 0
        let old = Task {
            await request.publishAfter(expect: original, current: { current }) {
                await lateSample.pause()
            } publish: { _ in writes += 1 }
        }
        try await lateSample.untilPaused()
        current = (request, UIImage())
        lateSample.release()
        await old.value
        XCTAssertEqual(writes, 0)

        current = (request, nil)
        let lateClear = ArtworkGate()
        let cancelled = Task {
            await request.publishAfter(expect: nil, current: { current }) {
                await lateClear.pause()
            } publish: { _ in writes += 1 }
        }
        try await lateClear.untilPaused()
        cancelled.cancel()
        lateClear.release()
        await cancelled.value
        XCTAssertEqual(writes, 0)
    }
}

@MainActor
private final class ArtworkGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func pause() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func untilPaused() async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while continuation == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        if continuation == nil {
            release()
            throw NSError(domain: "NowPlayingArtworkRaceTests: synthetic request never started", code: 1)
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
