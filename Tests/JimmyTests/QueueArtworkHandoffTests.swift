import UIKit
import XCTest
@testable import Jimmy

final class QueueArtworkHandoffTests: XCTestCase {
    private let source = CGRect(x: 20, y: 180, width: 60, height: 60)
    private let viewport = CGRect(x: 0, y: 100, width: 400, height: 550)
    private let slot = CGRect(x: 20, y: 680, width: 36, height: 36)
    private let episode = UUID()

    @MainActor private func anchored() -> QueueArtworkHandoff {
        let handoff = QueueArtworkHandoff()
        handoff.updateQueueViewport(viewport)
        handoff.updateSource(episodeID: episode, owner: UUID(), image: UIImage(), frame: source)
        handoff.updateDestination(slot)
        return handoff
    }

    @MainActor func testFirstPlayCannotFlyEvenWithStaleGeometry() {
        XCTAssertNil(anchored().tapped(episodeID: episode, hasCurrentEpisode: false, reduceMotion: false))
    }

    @MainActor func testMissingArtworkOrDestinationCannotFly() {
        let noArtwork = QueueArtworkHandoff()
        noArtwork.updateQueueViewport(viewport)
        noArtwork.updateDestination(slot)
        XCTAssertNil(noArtwork.tapped(episodeID: episode, hasCurrentEpisode: true, reduceMotion: false))

        let invalidDestination = anchored()
        invalidDestination.updateDestination(.zero)
        XCTAssertNil(invalidDestination.tapped(episodeID: episode, hasCurrentEpisode: true, reduceMotion: false))
    }

    @MainActor func testLoadedArtworkNeedsQueueViewportAndMustBeFullyVisible() {
        let noViewport = anchored()
        noViewport.updateQueueViewport(nil)
        XCTAssertNil(noViewport.tapped(episodeID: episode, hasCurrentEpisode: true, reduceMotion: false))

        let clipped = anchored()
        clipped.updateQueueViewport(viewport.offsetBy(dx: 0, dy: 100))
        XCTAssertNil(clipped.tapped(episodeID: episode, hasCurrentEpisode: true, reduceMotion: false))
    }

    @MainActor func testReduceMotionCannotFly() {
        XCTAssertNil(anchored().tapped(episodeID: episode, hasCurrentEpisode: true, reduceMotion: true))
    }

    @MainActor func testRapidTapInvalidatesFirstCandidateAndDoesNotArmSecond() async throws {
        let handoff = anchored()
        let next = UUID()
        handoff.updateSource(episodeID: next, owner: UUID(), image: UIImage(), frame: source)
        let start = ContinuousClock.now
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, hasCurrentEpisode: true,
                                                 reduceMotion: false, at: start))
        XCTAssertNil(handoff.tapped(episodeID: next, hasCurrentEpisode: true,
                                    reduceMotion: false, at: start.advanced(by: .milliseconds(100))))
        await handoff.accepted(token) { true }
        XCTAssertNil(handoff.flight)
    }

    @MainActor func testMovingDestinationInvalidatesPendingFlight() async throws {
        let handoff = anchored()
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, hasCurrentEpisode: true, reduceMotion: false))
        handoff.updateDestination(slot.offsetBy(dx: 0, dy: -12))
        await handoff.accepted(token) { true }
        XCTAssertNil(handoff.flight)
    }

    @MainActor func testAcceptedRequestCarriesSameImageFromCapturedRowToStableSlot() async throws {
        let handoff = QueueArtworkHandoff()
        let image = UIImage()
        handoff.updateQueueViewport(viewport)
        handoff.updateDestination(slot)
        handoff.updateSource(episodeID: episode, owner: UUID(), image: image, frame: source)
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, hasCurrentEpisode: true,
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
