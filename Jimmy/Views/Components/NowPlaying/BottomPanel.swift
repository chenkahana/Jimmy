import SwiftUI

/// The one panel Now Playing opens for speed, sleep and chapters. Ported from Boaz's `BottomPanel`.
///
///     if let panel {
///         BottomPanel(tint: backdrop, maxHeight: 0.6, onDismiss: { panel = nil }) { PanelContent() }
///     }
///     // and animate the state that inserts it with `BottomPanelStyle.motion`
///
/// - Dims the player above it slightly. Tapping the dimmed player or dragging the panel down calls `onDismiss`. A flick closes it even when short; it
///   keeps moving from where the finger let go instead of snapping back first.
/// - Glass tinted with the artwork color, 8 pt from the screen edges. Slides up from the bottom (insert it with `if`;
///   it brings its own transitions).
/// - `maxHeight` is a fraction of the screen height. Content keeps its natural height up to that; greedy content
///   (a `ScrollView`) fills it.
struct BottomPanel<Content: View>: View {
    let tint: ArtworkContrast?
    let maxHeight: CGFloat
    let onDismiss: () -> Void
    let content: Content

    init(tint: ArtworkContrast? = nil, maxHeight: CGFloat = 1, onDismiss: @escaping () -> Void,
         @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.maxHeight = maxHeight
        self.onDismiss = onDismiss
        self.content = content()
    }

    /// Live downward drag of the panel.
    @State private var drag: CGFloat = 0
    /// Height component of the drag when it started, so the panel follows the finger from zero instead of
    /// jumping by the gesture's minimum distance.
    @State private var dragOrigin: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.18 * (1 - BottomPanelDismissRule.progress(drag: drag, travel: proxy.size.height)))
                    .contentShape(.rect)
                    .onTapGesture(perform: onDismiss)
                    // The panel's escape action covers this for VoiceOver.
                    .accessibilityHidden(true)
                    .ignoresSafeArea()
                    .transition(.opacity)
                MaxHeight(proxy.size.height * maxHeight - 16) { content.frame(maxWidth: .infinity) }
                    .glassEffect(.regular.tint(tint?.color.opacity(0.4)),
                                 in: .rect(cornerRadius: BottomPanelStyle.cornerRadius))
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape, onDismiss)
                    .padding(8)
                    .offset(y: drag)
                    .gesture(dragToDismiss(travel: proxy.size.height))
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onAppear { NowPlayingZoomDismiss.isBlocked = true }
        .onDisappear { NowPlayingZoomDismiss.isBlocked = false }
    }

    /// Follows the finger, counts a quick flick as a dismiss even when it is short, and finishes the move
    /// from where the finger let go. It never snaps back before closing.
    private func dragToDismiss(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                if dragOrigin == nil { dragOrigin = value.translation.height }
                let down = value.translation.height - (dragOrigin ?? 0)
                // Follows a drag down; resists a drag up.
                drag = down > 0 ? down : -12 * (1 - exp(down / 40))
            }
            .onEnded { value in
                let down = value.translation.height - (dragOrigin ?? value.translation.height)
                dragOrigin = nil
                let velocity = value.velocity.height
                if BottomPanelDismissRule.shouldDismiss(translation: down, velocity: velocity) {
                    // Slide the rest of the way off screen at the speed of the flick, then close with no
                    // second animation: the panel is already gone.
                    let duration = reduceMotion ? 0.15
                        : BottomPanelDismissRule.exitDuration(remaining: travel - drag, velocity: velocity)
                    withAnimation(.easeOut(duration: duration)) {
                        drag = travel
                    } completion: {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction, onDismiss)
                    }
                } else {
                    withAnimation(BottomPanelStyle.motion(reduceMotion: reduceMotion)) { drag = 0 }
                }
            }
    }
}

/// When a drag on the panel closes it, and how long the exit takes.
enum BottomPanelDismissRule {
    /// A slow drag closes the panel once it is this far down (points).
    static let distance: CGFloat = 80
    /// A flick at least this fast (points per second) closes it even when short.
    static let flickVelocity: CGFloat = 700
    /// A flick up at least this fast keeps a long drag open.
    static let keepOpenVelocity: CGFloat = -500
    /// A drag shorter than this is a tap or a scroll, never a flick.
    static let minimumFlickTravel: CGFloat = 12

    static func shouldDismiss(translation: CGFloat, velocity: CGFloat) -> Bool {
        if translation > distance { return velocity > keepOpenVelocity }
        return translation > minimumFlickTravel && velocity > flickVelocity
    }

    /// Time to cover `remaining` points at the release `velocity`, kept between a blink and a short slide.
    static func exitDuration(remaining: CGFloat, velocity: CGFloat) -> Double {
        guard velocity > 0 else { return 0.28 }
        return min(max(Double(max(remaining, 0) / velocity), 0.12), 0.28)
    }

    /// 0 at rest, 1 once the panel has travelled `travel` points down.
    static func progress(drag: CGFloat, travel: CGFloat) -> Double {
        guard travel > 0 else { return 0 }
        return Double(min(max(drag / travel, 0), 1))
    }
}

/// Caps its content's height without stretching it (a `maxHeight` frame grows to the cap).
private struct MaxHeight: Layout {
    let limit: CGFloat
    init(_ limit: CGFloat) { self.limit = max(limit, 0) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = min(proposal.height ?? limit, limit)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The panel's shared motion and shape.
enum BottomPanelStyle {
    static let cornerRadius: CGFloat = 28

    static func motion(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3)
    }
}
