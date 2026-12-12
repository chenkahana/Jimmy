import UIKit
import XCTest
@testable import Jimmy

final class QueueArtworkHandoffTests: XCTestCase {
    private let source = CGRect(x: 20, y: 180, width: 60, height: 60)
    private let viewport = CGRect(x: 0, y: 100, width: 400, height: 550)
    private let slot = CGRect(x: 20, y: 680, width: 36, height: 36)
    private let episode = UUID()
    private let current = UUID()
    private let outgoingURL = URL(string: "https://example.invalid/outgoing")!


    @MainActor private func anchored() -> QueueArtworkHandoff {
        let handoff = QueueArtworkHandoff()
        handoff.updateQueueViewport(viewport)
        handoff.updateSource(episodeID: episode, owner: UUID(), image: UIImage(), frame: source)
        handoff.updateDestination(slot)
        handoff.updateAccessoryArtwork(episodeID: current, url: outgoingURL)
        return handoff
    }

    @MainActor func testFirstPlayCannotFlyEvenWithStaleGeometry() {
        XCTAssertNil(anchored().tapped(episodeID: episode, currentEpisodeID: nil, reduceMotion: false))
    }

    @MainActor func testMissingArtworkOrDestinationCannotFly() {
        let noArtwork = QueueArtworkHandoff()
        noArtwork.updateQueueViewport(viewport)
        noArtwork.updateDestination(slot)
        noArtwork.updateAccessoryArtwork(episodeID: current, url: outgoingURL)
        XCTAssertNil(noArtwork.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))

        let invalidDestination = anchored()
        invalidDestination.updateDestination(.zero)
        XCTAssertNil(invalidDestination.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))
    }

    @MainActor func testLoadedArtworkNeedsQueueViewportAndMustBeFullyVisible() {
        let noViewport = anchored()
        noViewport.updateQueueViewport(nil)
        XCTAssertNil(noViewport.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))

        let clipped = anchored()
        clipped.updateQueueViewport(viewport.offsetBy(dx: 0, dy: 100))
        XCTAssertNil(clipped.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))
    }

    @MainActor func testMismatchedAccessoryCoverDoesNotArmFlight() {
        let handoff = anchored()
        handoff.updateAccessoryArtwork(episodeID: UUID(), url: outgoingURL)
        XCTAssertNil(handoff.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))
    }

    @MainActor func testReduceMotionCannotFly() {
        XCTAssertNil(anchored().tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: true))
    }

    @MainActor func testRapidTapInvalidatesFirstCandidateAndDoesNotArmSecond() async throws {
        let handoff = anchored()
        let next = UUID()
        handoff.updateSource(episodeID: next, owner: UUID(), image: UIImage(), frame: source)
        let start = ContinuousClock.now
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current,
                                                 reduceMotion: false, at: start))
        XCTAssertNil(handoff.tapped(episodeID: next, currentEpisodeID: current,
                                    reduceMotion: false, at: start.advanced(by: .milliseconds(100))))
        await handoff.accepted(token) { true }
        XCTAssertNil(handoff.flight)
    }

    @MainActor func testMovingDestinationInvalidatesPendingFlight() async throws {
        let handoff = anchored()
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))
        handoff.updateDestination(slot.offsetBy(dx: 0, dy: -12))
        await handoff.accepted(token) { true }
        XCTAssertNil(handoff.flight)
    }

    @MainActor func testCoverIsHeldBeforeAndDuringFlightThenUsesArrivedBitmap() async throws {
        let handoff = anchored()
        let earlier = ContinuousClock.now.advanced(by: .seconds(-1))
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current,
                                                 reduceMotion: false, at: earlier))
        assertOutgoing(handoff, episode)
        assertLive(handoff, current)
        await handoff.accepted(token) { true }
        assertOutgoing(handoff, episode)
        let image = try XCTUnwrap(handoff.flight?.image)
        handoff.finishFlight(token)
        guard case .landed(let retained) = handoff.accessoryArtwork(for: episode) else {
            return XCTFail("The slot must render the flown image immediately at landing")
        }
        XCTAssertTrue(retained === image)

        let next = UUID()
        handoff.updateAccessoryArtwork(episodeID: episode, url: outgoingURL)
        handoff.updateSource(episodeID: next, owner: UUID(), image: UIImage(), frame: source)
        let nextToken = try XCTUnwrap(handoff.tapped(episodeID: next, currentEpisodeID: episode,
                                                    reduceMotion: false, at: earlier.advanced(by: .seconds(1))))
        guard case .outgoing(_, let repeatedImage) = handoff.accessoryArtwork(for: next) else {
            return XCTFail("The next flight must hold the bitmap already shown in the slot")
        }
        XCTAssertTrue(repeatedImage === image)
        await handoff.accepted(nextToken) { false }
        assertLive(handoff, next)
        handoff.playbackChanged(to: current)
        assertLive(handoff, current)
        assertLive(handoff, episode)
    }

    @MainActor func testRejectedAndCancelledHandoffsReleaseCoverWithoutStaleCompletion() async throws {
        let handoff = anchored()
        let earlier = ContinuousClock.now.advanced(by: .seconds(-2))
        let rejected = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current,
                                                    reduceMotion: false, at: earlier))
        assertOutgoing(handoff, episode)
        await handoff.accepted(rejected) { false }
        assertLive(handoff, episode)

        let active = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current,
                                                  reduceMotion: false, at: earlier.advanced(by: .seconds(1))))
        await handoff.accepted(active) { true }
        assertOutgoing(handoff, episode)
        handoff.invalidate()
        handoff.finishFlight(active)
        assertLive(handoff, episode)
        assertLive(handoff, current)
    }

    @MainActor private func assertOutgoing(_ handoff: QueueArtworkHandoff, _ id: UUID) {
        guard case .outgoing(let heldURL, _) = handoff.accessoryArtwork(for: id) else {
            return XCTFail("Expected the outgoing cover, not a blank or the incoming artwork")
        }
        XCTAssertEqual(heldURL, outgoingURL)
    }

    @MainActor private func assertLive(_ handoff: QueueArtworkHandoff, _ id: UUID) {
        guard case .live = handoff.accessoryArtwork(for: id) else {
            return XCTFail("The slot must follow the live episode immediately after cancellation or skip")
        }
    }

    @MainActor func testAcceptedRequestCarriesSameImageFromCapturedRowToStableSlot() async throws {
        let handoff = QueueArtworkHandoff()
        let image = UIImage()
        handoff.updateQueueViewport(viewport)
        handoff.updateDestination(slot)
        handoff.updateAccessoryArtwork(episodeID: current, url: outgoingURL)
        handoff.updateSource(episodeID: episode, owner: UUID(), image: image, frame: source)
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current,
                                                 reduceMotion: false, at: ContinuousClock.now.advanced(by: .seconds(-1))))
        XCTAssertNil(handoff.flight, "The animation cannot start before playback accepts the request")
        await handoff.accepted(token) { true }
        let flight = try XCTUnwrap(handoff.flight)
        XCTAssertTrue(flight.image === image)
        XCTAssertEqual(flight.source, source)
        XCTAssertEqual(flight.destination, slot)
        XCTAssertEqual(flight.episodeID, episode)
    }
}
