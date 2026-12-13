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
    private let incomingURL = URL(string: "https://example.invalid/incoming")!

    @MainActor private func reference(_ id: UUID) -> QueueArtworkHandoff.AccessoryReference {
        if id == current { return .init(episodeID: id, title: "Outgoing", url: outgoingURL) }
        return .init(episodeID: id, title: "Incoming", url: incomingURL)
    }

    @MainActor private func anchored() -> QueueArtworkHandoff {
        let handoff = QueueArtworkHandoff()
        handoff.updateQueueViewport(viewport)
        handoff.updateSource(episodeID: episode, owner: UUID(), image: UIImage(), frame: source)
        handoff.updateDestination(slot)
        handoff.updateAccessoryReference(reference(current))
        return handoff
    }

    @MainActor func testFirstPlayCannotFlyEvenWithStaleGeometry() {
        XCTAssertNil(anchored().tapped(episodeID: episode, currentEpisodeID: nil, reduceMotion: false))
    }

    @MainActor func testMissingArtworkOrDestinationCannotFly() {
        let noArtwork = QueueArtworkHandoff()
        noArtwork.updateQueueViewport(viewport)
        noArtwork.updateDestination(slot)
        noArtwork.updateAccessoryReference(reference(current))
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
        handoff.updateAccessoryReference(reference(UUID()))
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

    @MainActor func testFlyingBitmapCannotPaintOverTheSlotBeforeThePairCommit() {
        let origin = CGPoint(x: 7, y: 14)
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 810)
        let mask = QueueArtworkFlightOverlay.visibleFlightPath(
            in: bounds, excluding: slot, overlayOrigin: origin
        )
        let localSlot = slot.offsetBy(dx: -origin.x, dy: -origin.y)
        let localSource = source.offsetBy(dx: -origin.x, dy: -origin.y)

        XCTAssertTrue(mask.contains(CGPoint(x: localSource.midX, y: localSource.midY), eoFill: true))
        // The center and both outer corners of the landing bitmap are all cut out.
        XCTAssertFalse(mask.contains(CGPoint(x: localSlot.midX, y: localSlot.midY), eoFill: true))
        XCTAssertFalse(mask.contains(CGPoint(x: localSlot.minX - 1.5, y: localSlot.minY), eoFill: true))
        XCTAssertFalse(mask.contains(CGPoint(x: localSlot.maxX + 1.5, y: localSlot.maxY), eoFill: true))
        XCTAssertTrue(mask.contains(CGPoint(x: localSlot.midX, y: localSlot.minY - 3), eoFill: true))
    }

    @MainActor func testTitleAndCoverAreHeldTogetherThenLandTogether() async throws {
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
        let landed = handoff.accessoryPresentation(for: reference(episode))
        XCTAssertEqual(landed.reference, reference(episode))
        XCTAssertTrue(landed.image === image, "The incoming title and bitmap appear together at landing")

        let next = UUID()
        handoff.updateAccessoryReference(reference(episode))
        handoff.updateSource(episodeID: next, owner: UUID(), image: UIImage(), frame: source)
        let nextToken = try XCTUnwrap(handoff.tapped(episodeID: next, currentEpisodeID: episode,
                                                    reduceMotion: false, at: earlier.advanced(by: .seconds(1))))
        let repeated = handoff.accessoryPresentation(for: reference(next))
        XCTAssertEqual(repeated.reference, reference(episode))
        XCTAssertTrue(repeated.image === image, "The next flight holds the same title and bitmap already shown")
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
        let presented = handoff.accessoryPresentation(for: reference(id))
        XCTAssertEqual(presented.reference, reference(current), "The outgoing title and URL must stay paired")
    }

    @MainActor private func assertLive(_ handoff: QueueArtworkHandoff, _ id: UUID) {
        let presented = handoff.accessoryPresentation(for: reference(id))
        XCTAssertEqual(presented.reference, reference(id), "The slot must follow the live episode after cancellation or skip")
        XCTAssertNil(presented.image)
    }

    @MainActor func testExpiredHoldFallsBackToLiveTitleAndPlaceholderWithoutStaleLanding() throws {
        let handoff = anchored()
        let start = ContinuousClock.now.advanced(by: .seconds(-2))
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current,
                                                 reduceMotion: false, at: start))
        let unavailable = QueueArtworkHandoff.AccessoryReference(episodeID: episode, title: "No cover", url: nil)
        XCTAssertEqual(handoff.accessoryPresentation(for: unavailable).reference, reference(current))

        handoff.expireHold(token)
        handoff.finishFlight(token)
        let presented = handoff.accessoryPresentation(for: unavailable)
        XCTAssertEqual(presented.reference, unavailable)
        XCTAssertNil(presented.image)
        XCTAssertNil(presented.reference.url)
    }

    @MainActor func testUnrelatedPlaybackCancelsThePendingPair() throws {
        let handoff = anchored()
        let token = try XCTUnwrap(handoff.tapped(episodeID: episode, currentEpisodeID: current, reduceMotion: false))
        handoff.playbackChanged(to: UUID())
        assertLive(handoff, episode)
        handoff.expireHold(token)
        handoff.finishFlight(token)
        assertLive(handoff, episode)
    }

    @MainActor func testMissingSourceArtDoesNotHoldOldPair() {
        let handoff = anchored()
        let missing = QueueArtworkHandoff.AccessoryReference(episodeID: UUID(), title: "Offline", url: nil)
        XCTAssertNil(handoff.tapped(episodeID: missing.episodeID, currentEpisodeID: current, reduceMotion: false))
        let presented = handoff.accessoryPresentation(for: missing)
        XCTAssertEqual(presented.reference, missing)
        XCTAssertNil(presented.image)
    }

    @MainActor func testAcceptedRequestCarriesSameImageFromCapturedRowToStableSlot() async throws {
        let handoff = QueueArtworkHandoff()
        let image = UIImage()
        handoff.updateQueueViewport(viewport)
        handoff.updateDestination(slot)
        handoff.updateAccessoryReference(reference(current))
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
