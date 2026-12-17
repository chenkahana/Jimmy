import SwiftUI
import UIKit

/// Visual-only state for the explicit Queue Play button. The player never waits for this object.
@MainActor @Observable
final class QueueArtworkHandoff {
    struct AccessoryReference: Equatable {
        let episodeID: UUID
        let title: String
        let url: URL?
        /// The show's cover, shown when the episode's own doesn't load.
        var showURL: URL?
    }

    struct AccessoryPresentation {
        let reference: AccessoryReference
        let image: UIImage?
    }

    struct Flight {
        let token: UInt64
        let episodeID: UUID
        let image: UIImage
        let source: CGRect
        let destination: CGRect
        let outgoing: AccessoryPresentation
    }

    private struct Source {
        let owner: UUID
        let image: UIImage
        let frame: CGRect
    }

    @ObservationIgnored private var sources: [UUID: Source] = [:]
    @ObservationIgnored private var queueViewport: CGRect?
    @ObservationIgnored private var destination: CGRect?
    @ObservationIgnored private var accessoryReference: AccessoryReference?
    @ObservationIgnored private var holdTimeout: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var lastTap: ContinuousClock.Instant?
    @ObservationIgnored private var pending: Flight?
    // View updates on playback identity to enter the hold, and on invalidation to leave it.
    // Do not publish a new presentation state before sending every ordinary playback request.
    private var presentationRevision: UInt64 = 0
    private var landed: (episodeID: UUID, image: UIImage)?
    private(set) var flight: Flight?
    private(set) var arrived = false

    func updateSource(episodeID: UUID, owner: UUID, image: UIImage?, frame: CGRect?) {
        if let image, let frame, Self.valid(frame) {
            sources[episodeID] = Source(owner: owner, image: image, frame: frame)
            // The live artwork may have just resolved past what `landed` captured;
            // re-check it on the next read instead of holding the captured bitmap forever.
            if landed?.episodeID == episodeID { presentationRevision &+= 1 }
        } else if sources[episodeID]?.owner == owner {
            sources.removeValue(forKey: episodeID)
        }
    }

    func updateQueueViewport(_ frame: CGRect?) {
        let frame = frame.flatMap { Self.valid($0) ? $0 : nil }
        if let previous = queueViewport, let frame, Self.matches(previous, frame) { return }
        if queueViewport != frame { invalidate() }
        queueViewport = frame
    }

    func updateDestination(_ frame: CGRect?) {
        let frame = frame.flatMap { Self.valid($0) ? $0 : nil }
        if let previous = destination, let frame, Self.matches(previous, frame) { return }
        if destination != frame { invalidate() }
        destination = frame
    }

    func updateAccessoryReference(_ reference: AccessoryReference) {
        accessoryReference = reference
    }

    func accessoryPresentation(for reference: AccessoryReference) -> AccessoryPresentation {
        _ = presentationRevision
        if let active = flight ?? pending, active.episodeID == reference.episodeID {
            return active.outgoing
        }
        guard let landed, landed.episodeID == reference.episodeID else {
            return AccessoryPresentation(reference: reference, image: nil)
        }
        // Keep the captured bitmap only until the live artwork URL has its own image
        // ready, so the slot never falls back through a placeholder to get there.
        if let url = reference.url, BulletproofImageCache.shared.memoryCachedImage(for: url) != nil {
            return AccessoryPresentation(reference: reference, image: nil)
        }
        return AccessoryPresentation(reference: reference, image: landed.image)
    }

    /// Capture the tapped row's original position before playback promotes it in the list.
    /// No fetch or decode: only the image already drawn in that row is eligible.
    func tapped(episodeID: UUID?, currentEpisodeID: UUID?, reduceMotion: Bool,
                at now: ContinuousClock.Instant = ContinuousClock.now) -> UInt64? {
        let isBurst = lastTap.map { $0.duration(to: now) < .milliseconds(180) } ?? false
        lastTap = now
        invalidate()
        guard !isBurst, !reduceMotion, let episodeID, let currentEpisodeID,
              let accessoryReference, accessoryReference.episodeID == currentEpisodeID,
              let source = sources[episodeID], let queueViewport,
              queueViewport.insetBy(dx: -1, dy: -1).contains(source.frame),
              let destination else { return nil }
        let outgoingImage: UIImage? = landed.flatMap { $0.episodeID == currentEpisodeID ? $0.image : nil }
        let candidate = Flight(token: generation, episodeID: episodeID, image: source.image,
                               source: source.frame, destination: destination,
                               outgoing: AccessoryPresentation(reference: accessoryReference, image: outgoingImage))
        pending = candidate
        return candidate.token
    }

    /// Wait only for visual intent to settle, after the existing Play call has completed.
    /// Superseded requests still run exactly as they did before.
    func accepted(_ token: UInt64, isStillEligible: @MainActor () -> Bool) async {
        guard pending?.token == token else { return }
        if let lastTap {
            let remaining = lastTap.advanced(by: .milliseconds(180))
            if ContinuousClock.now < remaining {
                try? await ContinuousClock().sleep(until: remaining)
            }
        }
        guard let candidate = pending, candidate.token == token else { return }
        guard !Task.isCancelled, isStillEligible(), !UIAccessibility.isReduceMotionEnabled,
              let destination, Self.matches(candidate.destination, destination) else {
            invalidate()
            return
        }

        arrived = false
        flight = candidate
        pending = nil
    }

    func animate(_ token: UInt64) {
        guard flight?.token == token, !UIAccessibility.isReduceMotionEnabled else {
            if flight?.token == token { invalidate() }
            return
        }
        withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22), completionCriteria: .logicallyComplete) {
            arrived = true
        } completion: {
            self.finishFlight(token)
        }
    }

    func finishFlight(_ token: UInt64) {
        guard let flight, flight.token == token else { return }
        // Same bitmap and ownership on arrival: the slot never exposes a placeholder
        // between removal of the floating artwork and display of the final cover.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            landed = (flight.episodeID, flight.image)
            invalidate()
        }
    }

    func playbackChanged(to episodeID: UUID?) {
        if let active = flight ?? pending, active.episodeID != episodeID { invalidate() }
        if let landed, landed.episodeID != episodeID { self.landed = nil }

        // Start the visual-only bound after the live identity changes, never on
        // the critical path to Play. An unaccepted request or stalled overlay
        // must not leave the outgoing pair on screen indefinitely.
        if let active = flight ?? pending, active.episodeID == episodeID {
            let token = active.token
            holdTimeout?.cancel()
            holdTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(900)) }
                catch { return }
                self?.expireHold(token)
            }
        }
    }

    func expireHold(_ token: UInt64) {
        guard (flight ?? pending)?.token == token else { return }
        // The live reference owns both its title and URL. If its art is absent
        // or unresolved, its own loader shows a neutral placeholder.
        invalidate()
    }

    func invalidate() {
        generation &+= 1
        if let holdTimeout {
            holdTimeout.cancel()
            self.holdTimeout = nil
        }
        if pending != nil {
            pending = nil
            presentationRevision &+= 1
        }
        // An idle handoff has nothing to cancel. Avoid notifying SwiftUI
        // observers for no-op resets on the playback request path.
        if flight != nil { flight = nil }
        if arrived { arrived = false }
    }

    private static func valid(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
    }

    private static func matches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 1 && abs(lhs.minY - rhs.minY) < 1
            && abs(lhs.width - rhs.width) < 1 && abs(lhs.height - rhs.height) < 1
    }
}

struct QueueArtworkFlightOverlay: View {
    let handoff: QueueArtworkHandoff

    var body: some View {
        GeometryReader { proxy in
            if let flight = handoff.flight {
                let frame = handoff.arrived ? flight.destination : flight.source
                let origin = proxy.frame(in: .global).origin
                Image(uiImage: flight.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: frame.width, height: frame.height)
                    .clipShape(RoundedRectangle(cornerRadius: frame.width * 0.18))
                    .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
                    .id(flight.token)
                    .task {
                        // Give SwiftUI the initial layout before changing to the destination.
                        await Task.yield()
                        handoff.animate(flight.token)
                    }
                    .mask(alignment: .topLeading) {
                        // The overlay is above the system accessory. Leave its
                        // artwork slot uncovered until finishFlight replaces the pair.
                        Self.visibleFlightPath(
                            in: CGRect(origin: .zero, size: proxy.size),
                            excluding: flight.destination, overlayOrigin: origin
                        )
                        .fill(.white, style: FillStyle(eoFill: true))
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func visibleFlightPath(in bounds: CGRect, excluding destination: CGRect,
                                  overlayOrigin: CGPoint) -> Path {
        let slot = destination.offsetBy(dx: -overlayOrigin.x, dy: -overlayOrigin.y)
        // Frame matching tolerates <1 pt on position and size independently.
        // Protect the outside edge too, including subpixel rasterization.
        let protectedSlot = slot.insetBy(dx: -2, dy: -2).intersection(bounds)
        return Path { path in
            path.addRect(bounds)
            if !protectedSlot.isNull && !protectedSlot.isEmpty {
                path.addRect(protectedSlot)
            }
        }
    }
}
