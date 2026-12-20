import SwiftUI
import QuartzCore

/// Drag-to-reorder for the queue, with the team board's motion.
///
/// Hold a row for 250ms: a copy of the row lifts, a little larger and with a deeper shadow, follows the
/// finger vertically and tilts toward the hand's sideways speed. The row itself stays behind as a tinted slot that moves
/// to where the episode will land, and the rows around it make room. Near the top or bottom edge the list scrolls.
/// On release the copy flies into the slot and settles flat as it lands, then the real row
/// takes its place. A hold without movement does not reorder. With Reduce Motion on, nothing tilts or flies.
@MainActor
@Observable
final class QueueReorder {
    // The board's curves: rows make room on `slot`, the copy flies on `travel`, and lifts on `arrive`.
    static let slot = Animation.spring(duration: 0.34, bounce: 0.10)
    static let travel = Animation.spring(duration: 0.36, bounce: 0.08)
    static let arrive = Animation.spring(duration: 0.24, bounce: 0.2)

    /// The lifted episode, whose row shows as the slot.
    private(set) var id: UUID?
    private(set) var currentFirstAtLift: Bool?
    /// Where the copy is drawn, in global coordinates.
    private(set) var ghostFrame: CGRect = .zero
    /// The point of the row the finger holds, which the copy scales and tilts around.
    private(set) var anchor: UnitPoint = .center
    private(set) var lifted = false
    private(set) var tilt: Double = 0

    /// Each visible row's frame in global coordinates, kept current by the rows.
    @ObservationIgnored var frames: [UUID: CGRect] = [:]
    @ObservationIgnored var controlFrames: [UUID: CGRect] = [:]
    /// The list's scroll view, found by its rows, which scrolls near an edge and holds still while a row is held.
    @ObservationIgnored weak var scrollView: UIScrollView?
    @ObservationIgnored private var startPoint: CGPoint?
    @ObservationIgnored private var dragged = false
    @ObservationIgnored private var rows: Binding<[Episode]>?
    @ObservationIgnored private var onLand: ((UUID, Bool) -> Void)?
    @ObservationIgnored private var startIndex = 0
    @ObservationIgnored private var grab: CGSize = .zero
    @ObservationIgnored private var finger: CGPoint?
    @ObservationIgnored private var lastMove: CFTimeInterval = 0
    @ObservationIgnored private var velocityX: CGFloat = 0
    @ObservationIgnored private var landing = false
    @ObservationIgnored private var endedAt: CFTimeInterval = 0
    @ObservationIgnored private var reduceMotion = false
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// True from the lift until the copy has landed; the queue holds back store updates meanwhile.
    var isActive: Bool { id != nil }

    /// The release that ends a drag is not a tap on the row.
    var allowsTap: Bool {
        !isActive && CACurrentMediaTime() - endedAt > 0.3
    }

    /// The press has passed 250ms. Lift immediately, before expecting it to move.
    func hold(
        at location: CGPoint, rows: Binding<[Episode]>,
        currentFirst: Bool, onLand: @escaping (UUID, Bool) -> Void
    ) {
        guard !isActive, !landing,
              let held = frames.first(where: { $0.value.contains(location) })?.key,
              controlFrames[held]?.contains(location) != true else { return }
        lift(held, at: location, rows: rows, currentFirst: currentFirst, onLand: onLand)
        guard isActive else { return }
        startPoint = location
        // Disable the pan only after the press claims a card; a quick swipe still scrolls normally.
        scrollView?.panGestureRecognizer.isEnabled = false
    }

    func drag(to location: CGPoint) {
        guard let start = startPoint, isActive, !landing else { return }
        // Small touch jitter, including a stationary hold near an edge, must not reorder or scroll.
        guard dragged || hypot(location.x - start.x, location.y - start.y) > 6 else { return }
        dragged = true
        let now = CACurrentMediaTime()
        if let finger {
            let perFrame = (location.x - finger.x) / max(now - lastMove, 0.008) * 0.016
            velocityX = velocityX * 0.6 + perFrame * 0.4
        }
        finger = location
        lastMove = now
        let drift = reduceMotion ? 0 : 7 * tanh((location.x - start.x) / 28)
        ghostFrame.origin = CGPoint(x: start.x - grab.width + drift, y: location.y - grab.height)
        retarget()
    }

    /// The flight's end is the slot as laid out now, so the copy lands exactly where the real row appears.
    func land(cancelled: Bool = false) {
        guard let id, !landing else { return }
        startPoint = nil
        scrollView?.panGestureRecognizer.isEnabled = true
        endedAt = CACurrentMediaTime()
        landing = true
        ticker?.cancel()
        if cancelled {
            // If iOS interrupts the gesture, undo any tentative slot moves without committing them.
            if let rows, let index = rows.wrappedValue.firstIndex(where: { $0.id == id }), index != startIndex {
                rows.wrappedValue.move(fromOffsets: IndexSet(integer: index), toOffset: startIndex + (index < startIndex ? 1 : 0))
            }
            return finish()
        }
        guard let slot = frames[id], !reduceMotion else { return finish() }
        withAnimation(Self.travel) {
            ghostFrame = slot
            lifted = false
            tilt = 0
        } completion: { [weak self] in
            self?.finish()
        }
    }

    private func lift(
        _ episodeID: UUID, at start: CGPoint, rows: Binding<[Episode]>,
        currentFirst: Bool, onLand: @escaping (UUID, Bool) -> Void
    ) {
        guard let frame = frames[episodeID],
              let index = rows.wrappedValue.firstIndex(where: { $0.id == episodeID }) else { return }
        reduceMotion = UIAccessibility.isReduceMotionEnabled
        currentFirstAtLift = currentFirst
        self.rows = rows
        self.onLand = onLand
        startIndex = index
        grab = CGSize(width: start.x - frame.minX, height: start.y - frame.minY)
        anchor = UnitPoint(x: grab.width / max(frame.width, 1), y: grab.height / max(frame.height, 1))
        ghostFrame = frame
        finger = nil
        dragged = false
        velocityX = 0
        tilt = 0
        id = episodeID
        if !reduceMotion { withAnimation(Self.arrive) { lifted = true } }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                self?.step()
            }
        }
    }

    // Each frame: ease the tilt toward the hand's sideways speed, scroll near an edge, and follow the slot.
    private func step() {
        guard id != nil, !landing, dragged else { return }
        velocityX *= 0.85
        let want = reduceMotion ? 0 : min(3, max(-3, 1.2 + Double(velocityX) * 0.35))
        let next = tilt + (want - tilt) * 0.25
        if abs(next - tilt) > 0.01 { tilt = next }
        autoScroll()
        retarget()
    }

    private func autoScroll() {
        guard let finger, let scrollView else { return }
        let edge: CGFloat = 60
        let insets = scrollView.adjustedContentInset
        let visible = scrollView.convert(scrollView.bounds, to: nil)
        let top = visible.minY + insets.top
        let bottom = visible.maxY - insets.bottom
        let speed = { (depth: CGFloat) in (1 - max(0, depth) / edge) * 14 }
        var delta: CGFloat = 0
        if finger.y < top + edge {
            delta = -speed(finger.y - top)
        } else if finger.y > bottom - edge {
            delta = speed(bottom - finger.y)
        }
        guard delta != 0 else { return }
        let minY = -insets.top
        let maxY = max(minY, scrollView.contentSize.height + insets.bottom - scrollView.bounds.height)
        let target = min(maxY, max(minY, scrollView.contentOffset.y + delta))
        guard abs(target - scrollView.contentOffset.y) > 0.5 else { return }
        scrollView.contentOffset.y = target
    }

    // The slot moves one row at a time, once the copy's middle passes the middle of the row next to it.
    private func retarget() {
        guard let id, !landing, let rows,
              let index = rows.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
        let episodes = rows.wrappedValue
        let middle = ghostFrame.midY
        var destination: Int?
        if index + 1 < episodes.count, let next = frames[episodes[index + 1].id], middle > next.midY {
            destination = index + 2
        } else if index > 0, let previous = frames[episodes[index - 1].id], middle < previous.midY {
            destination = index - 1
        }
        guard let destination else { return }
        withAnimation(reduceMotion ? nil : Self.slot) {
            rows.wrappedValue.move(fromOffsets: IndexSet(integer: index), toOffset: destination)
        }
    }

    private func finish() {
        guard let id else { return }
        let moved = rows?.wrappedValue.firstIndex(where: { $0.id == id }) != startIndex
        self.id = nil
        currentFirstAtLift = nil
        lifted = false
        tilt = 0
        landing = false
        endedAt = CACurrentMediaTime()
        onLand?(id, moved)
        rows = nil
        onLand = nil
    }
}

/// The list owns the press so it stays alive as SwiftUI moves its rows. The recognizer leaves short
/// taps and swipes alone, and ignores a press that starts on the row's buttons.
struct QueueReorderPress: UIGestureRecognizerRepresentable {
    let reorder: QueueReorder
    let rows: Binding<[Episode]>
    let isEnabled: Bool
    let currentFirst: Bool
    /// The lifted episode has landed, and whether it moved.
    let onLand: (UUID, Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.25
        press.cancelsTouchesInView = false
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context: Context) {
        press.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let location = context.converter.location(in: .global)
        switch press.state {
        case .began:
            reorder.hold(at: location, rows: rows, currentFirst: currentFirst, onLand: onLand)
        case .changed:
            reorder.drag(to: location)
        case .ended:
            reorder.land()
        case .cancelled, .failed:
            reorder.land(cancelled: true)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// Finds the list's scroll view for `QueueReorder`, from inside a row: SwiftUI gives a list no way to scroll by an
/// amount, or to stop its pan at once.
struct QueueScrollViewProbe: UIViewRepresentable {
    let reorder: QueueReorder

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.found = { [weak reorder] in reorder?.scrollView = $0 }
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        var found: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            if let scrollView = ancestor as? UIScrollView { found?(scrollView) }
        }
    }
}

/// The lifted copy of the held row, drawn over the queue.
struct QueueReorderGhost<Row: View>: View {
    let reorder: QueueReorder
    @ViewBuilder let row: (UUID) -> Row
    @Environment(\.colorScheme) private var scheme
    @Environment(\.jimmyTheme) private var theme

    private var shadowTint: Color {
        JimmyDesign.QueuePalette(scheme: scheme, theme: theme.palette).canvas
    }

    var body: some View {
        GeometryReader { proxy in
            if let id = reorder.id {
                let origin = proxy.frame(in: .global).origin
                let frame = reorder.ghostFrame
                row(id)
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(reorder.lifted ? 1.025 : 1, anchor: reorder.anchor)
                    .rotationEffect(.degrees(reorder.tilt), anchor: reorder.anchor)
                    .compositingGroup()
                    .shadow(
                        color: JimmyDesign.Shadow.tinted(by: shadowTint, opacity: reorder.lifted ? 0.26 : 0),
                        radius: reorder.lifted ? 22 : 0,
                        x: 0,
                        y: reorder.lifted ? 14 : 0
                    )
                    .offset(x: frame.minX - origin.x, y: frame.minY - origin.y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
