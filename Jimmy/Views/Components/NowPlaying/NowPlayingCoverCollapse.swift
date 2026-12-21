import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var nowPlayingCoverCollapse: NowPlayingCoverCollapse? = nil
}

/// One bridge per app shell. The anchors publish the artwork actually visible in that shell;
/// neither a different scene nor a stale SwiftUI view can become the landing point.
@Observable @MainActor
final class NowPlayingCoverCollapse {
    enum Role: Equatable { case mini, expanded }

    private(set) var hidesCovers = false
    @ObservationIgnored private weak var mini: CoverAnchor?
    @ObservationIgnored private weak var expanded: CoverAnchor?

    func connect(_ view: CoverAnchor, role: Role) {
        if role == .mini { mini = view } else { expanded = view }
    }

    func disconnect(_ view: CoverAnchor) {
        if mini === view { mini = nil }
        if expanded === view { expanded = nil }
    }

    func start(in controller: UIViewController) -> Flight? {
        guard let window = controller.view.window, let mini, let expanded,
              mini.window === window, expanded.window === window,
              expanded.isDescendant(of: controller.view),
              !mini.bounds.isEmpty, !expanded.bounds.isEmpty else { return nil }
        let start = expanded.convert(expanded.bounds, to: window)
        let end = mini.convert(mini.bounds, to: window)
        guard start.intersects(window.bounds), end.intersects(window.bounds) else { return nil }
        let hero = UIImageView(image: expanded.image ?? mini.image)
        hero.backgroundColor = .secondarySystemBackground
        hero.contentMode = .scaleAspectFill
        hero.clipsToBounds = true
        hero.layer.cornerCurve = .continuous
        hero.isUserInteractionEnabled = false
        hero.accessibilityElementsHidden = true
        let flight = Flight(hero: hero, start: start, end: end)
        flight.apply(0, content: controller.view)
        window.addSubview(hero)
        hidesCovers = true
        return flight
    }

    func restore() { hidesCovers = false }

    struct Flight {
        let hero: UIImageView
        let start: CGRect
        let end: CGRect

        var fingerTravel: CGFloat { max(180, end.midY - start.midY) }

        func apply(_ fraction: CGFloat, content: UIView) {
            let p = min(1, max(0, fraction))
            func distance(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
            hero.frame = CGRect(x: distance(start.minX, end.minX), y: distance(start.minY, end.minY),
                                width: distance(start.width, end.width), height: distance(start.height, end.height))
            hero.layer.cornerRadius = distance(start.width, end.width) * 0.18
            // Only the cover moves. Dim the rest in place so no second zoom snapshot appears.
            content.alpha = max(0.02, 1 - min(1, p * 1.42))
        }
    }

    final class CoverAnchor: UIView {
        weak var owner: NowPlayingCoverCollapse?
        var role: Role = .mini
        var image: UIImage?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { owner?.disconnect(self) }
            else { owner?.connect(self, role: role) }
        }
    }
}

private struct NowPlayingCoverAnchor: UIViewRepresentable {
    let bridge: NowPlayingCoverCollapse?
    let role: NowPlayingCoverCollapse.Role
    let image: UIImage?

    func makeUIView(context: Context) -> NowPlayingCoverCollapse.CoverAnchor {
        NowPlayingCoverCollapse.CoverAnchor()
    }

    func updateUIView(_ view: NowPlayingCoverCollapse.CoverAnchor, context: Context) {
        if view.owner !== bridge { view.owner?.disconnect(view) }
        view.owner = bridge
        view.role = role
        view.image = image
        if view.window != nil { bridge?.connect(view, role: role) }
    }
}

private struct NowPlayingCoverMarker: ViewModifier {
    @Environment(\.nowPlayingCoverCollapse) private var collapse
    let role: NowPlayingCoverCollapse.Role
    let image: UIImage?

    func body(content: Content) -> some View {
        content.opacity(collapse?.hidesCovers == true ? 0 : 1)
            .background { NowPlayingCoverAnchor(bridge: collapse, role: role, image: image).accessibilityHidden(true) }
    }
}

extension View {
    func nowPlayingCoverAnchor(_ role: NowPlayingCoverCollapse.Role, image: UIImage?) -> some View {
        modifier(NowPlayingCoverMarker(role: role, image: image))
    }
}
