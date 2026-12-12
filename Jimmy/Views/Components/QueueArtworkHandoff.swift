import SwiftUI
import UIKit

/// Visual-only state for the explicit Queue Play button. The player never waits for this object.
@MainActor @Observable
final class QueueArtworkHandoff {
    struct Flight {
        let token: UInt64
        let episodeID: UUID
        let image: UIImage
        let source: CGRect
        let destination: CGRect
    }

    private struct Source {
        let owner: UUID
        let image: UIImage
        let frame: CGRect
    }

    @ObservationIgnored private var sources: [UUID: Source] = [:]
    @ObservationIgnored private var queueViewport: CGRect?
    @ObservationIgnored private var destination: CGRect?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var lastTap: ContinuousClock.Instant?
    @ObservationIgnored private var pending: Flight?
    private(set) var flight: Flight?
    private(set) var arrived = false

    func updateSource(episodeID: UUID, owner: UUID, image: UIImage?, frame: CGRect?) {
        if let image, let frame, Self.valid(frame) {
            sources[episodeID] = Source(owner: owner, image: image, frame: frame)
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

    /// Capture the tapped row's original position before playback promotes it in the list.
    /// No fetch or decode: only the image already drawn in that row is eligible.
    func tapped(episodeID: UUID?, hasCurrentEpisode: Bool, reduceMotion: Bool,
                at now: ContinuousClock.Instant = ContinuousClock.now) -> UInt64? {
        let isBurst = lastTap.map { $0.duration(to: now) < .milliseconds(180) } ?? false
        lastTap = now
        invalidate()
        guard !isBurst, hasCurrentEpisode, !reduceMotion, let episodeID,
              let source = sources[episodeID], let queueViewport,
              queueViewport.insetBy(dx: -1, dy: -1).contains(source.frame),
              let destination else { return nil }
        let candidate = Flight(token: generation, episodeID: episodeID, image: source.image,
                               source: source.frame, destination: destination)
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
        guard !Task.isCancelled, let candidate = pending, candidate.token == token else { return }
        pending = nil
        guard isStillEligible(), !UIAccessibility.isReduceMotionEnabled,
              let destination, Self.matches(candidate.destination, destination) else { return }

        arrived = false
        flight = candidate
    }

    func animate(_ token: UInt64) {
        guard flight?.token == token, !UIAccessibility.isReduceMotionEnabled else {
            if flight?.token == token { invalidate() }
            return
        }
        withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22), completionCriteria: .logicallyComplete) {
            arrived = true
        } completion: {
            if self.flight?.token == token { self.invalidate() }
        }
    }

    func playbackChanged(to episodeID: UUID?) {
        if let flight, flight.episodeID != episodeID { invalidate() }
    }

    func invalidate() {
        generation &+= 1
        pending = nil
        flight = nil
        arrived = false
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
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
