import SwiftUI
import UIKit

/// Now Playing grows out of the mini player and shrinks back into it.
///
/// SwiftUI's `matchedTransitionSource` reads the tab bar accessory's frame in the wrong place (36 pt off with the
/// tab bar at full size, far more once it minimizes), so the zoom landed beside the pill and then jumped. This
/// presents through UIKit's zoom transition instead, with the mini and expanded artwork as the two aligned
/// rectangles. UIKit reads their frames for each transition and runs the interactive, cancellable
/// swipe-down dismiss. Under Reduce Motion, and on iPad, Now Playing opens as a standard sheet.
extension View {
    /// `onDismiss` runs once a swipe-down has closed it. Read `isPresented` in `body`, so SwiftUI tracks it.
    func nowPlayingZoomPresentation<Content: View>(
        isPresented: Bool,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        background(NowPlayingZoomPresenter(isPresented: isPresented, onDismiss: onDismiss, content: content))
    }

    /// Marks the artwork in the mini player, not the surrounding pill.
    func nowPlayingZoomSource() -> some View {
        background(NowPlayingZoomSourceAnchor().accessibilityHidden(true))
    }

    /// Gives UIKit the matching artwork rectangle inside the expanded presentation.
    func nowPlayingZoomAlignment() -> some View {
        background(NowPlayingZoomDestinationAnchor().accessibilityHidden(true))
    }
}

/// While a panel is up, a drag down closes the panel, not Now Playing: UIKit's swipe-down would start with the
/// panel's own drag and take the whole player with it.
@MainActor
enum NowPlayingZoomDismiss {
    /// A count, not a flag: a panel closing while the next one opens may disappear after the new one appears.
    static var openPanels = 0
    static var isBlocked: Bool { openPanels > 0 }
}

/// The mini player's view, for UIKit to read at the start of each transition.
@MainActor
private enum NowPlayingZoomSource {
    static weak var view: UIView?
}

private struct NowPlayingZoomSourceAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> AnchorView { AnchorView() }
    func updateUIView(_ uiView: AnchorView, context: Context) {}

    /// UIKit takes the zoom's start and end corners from the source artwork's view.
    final class AnchorView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.cornerCurve = .continuous
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { NowPlayingZoomSource.view = self }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height * 0.18
        }
    }
}

private struct NowPlayingZoomDestinationAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> AnchorView { AnchorView() }
    func updateUIView(_ uiView: AnchorView, context: Context) {}

    final class AnchorView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }
    }

    // Find only the anchor in the current presentation's own tree. The mini player and any
    // other windows can never supply this rect, even if they are updating during a gesture.
    static func rect(in root: UIView) -> CGRect? {
        func anchor(in view: UIView) -> AnchorView? {
            if let candidate = view as? AnchorView, !candidate.bounds.isEmpty { return candidate }
            for child in view.subviews {
                if let result = anchor(in: child) { return result }
            }
            return nil
        }
        guard let artwork = anchor(in: root) else { return nil }
        return artwork.convert(artwork.bounds, to: root)
    }
}

struct NowPlayingZoomPresenter<Content: View>: UIViewControllerRepresentable {
    let isPresented: Bool
    let onDismiss: () -> Void
    let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isHidden = true
        return controller
    }

    func updateUIViewController(_ presenter: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onDismissed = onDismiss
        coordinator.makeController = { [content] in Self.makeController(content: content) }
        coordinator.presented?.rootView = AnyView(content().font(.jimmy(.body)))
        coordinator.update(isPresented: isPresented, from: presenter)
    }

    private static func makeController(content: () -> Content) -> HostingController {
        let controller = HostingController(rootView: AnyView(content().font(.jimmy(.body))))
        // Jimmy runs on iPad as an iPhone app (idiom .phone), where full screen puts the close button under the
        // window controls, so iPad keeps the sheet.
        if UIAccessibility.isReduceMotionEnabled || UIDevice.current.model.hasPrefix("iPad") {
            controller.modalPresentationStyle = .pageSheet
        } else {
            // Over, not instead of, the tab view: it stays in the window, so SwiftUI keeps updating it (the close
            // button's state change reaches this presenter) and the pill is laid out where it will be on close.
            controller.modalPresentationStyle = .overFullScreen
            let options = UIViewController.Transition.ZoomOptions()
            options.interactiveDismissShouldBegin = { _ in !NowPlayingZoomDismiss.isBlocked }
            options.alignmentRectProvider = { context in
                NowPlayingZoomDestinationAnchor.rect(in: context.zoomedViewController.view)
            }
            controller.preferredTransition = .zoom(options: options) { _ in
                guard let source = NowPlayingZoomSource.view, source.window != nil else { return nil }
                return source
            }
        }
        return controller
    }

    @MainActor
    final class Coordinator {
        /// Set only once UIKit has taken the controller, so a refused presentation leaves nothing behind.
        var presented: HostingController?
        var wantsPresentation = false
        var onDismissed: (() -> Void)?
        var makeController: () -> HostingController = { HostingController(rootView: AnyView(EmptyView())) }
        private weak var presenter: UIViewController?
        /// The state asked for the close (the chevron), rather than a swipe-down.
        private var closeRequested = false

        func update(isPresented: Bool, from presenter: UIViewController) {
            self.presenter = presenter
            wantsPresentation = isPresented
            if let presented {
                if !isPresented {
                    closeRequested = true
                    if !presented.isBeingDismissed { presented.dismiss(animated: true) }
                }
            } else if isPresented {
                present(newController(), from: presenter)
            }
        }

        private func newController() -> HostingController {
            closeRequested = false
            let controller = makeController()
            controller.onDisappearAfterDismissal = { [weak self] in self?.didDismiss() }
            return controller
        }

        private func didDismiss() {
            presented = nil
            guard closeRequested, wantsPresentation else {
                onDismissed?()
                return
            }
            // Asked to open again (a deep link, say) while closing: open once it has gone, and keep that request.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presented == nil, self.wantsPresentation, let presenter = self.presenter else {
                    return
                }
                self.present(self.newController(), from: presenter)
            }
        }

        func present(_ controller: HostingController, from presenter: UIViewController) {
            // UIKit sometimes shows a controller it first refused, once the sheet in its way has gone.
            if controller.presentingViewController != nil {
                presented = controller
                if !wantsPresentation { controller.dismiss(animated: true) }
                return
            }
            // Over whatever is already up (Settings, say, when a deep link opens Now Playing).
            var top = presenter
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            top.present(controller, animated: true)
            if controller.presentingViewController != nil {
                presented = controller
            } else if let leaving = top.transitionCoordinator {
                // UIKit refuses, silently, while a sheet is still leaving: try again once it has gone.
                leaving.animate(alongsideTransition: nil) { [weak self, weak presenter] _ in
                    DispatchQueue.main.async {
                        guard let self, let presenter, self.presented == nil,
                              self.wantsPresentation || controller.presentingViewController != nil else { return }
                        self.present(controller, from: presenter)
                    }
                }
            } else {
                // Refused for good: hand the state back (after this view update), so the next tap presents.
                DispatchQueue.main.async { [onDismissed] in onDismissed?() }
            }
        }
    }

    final class HostingController: UIHostingController<AnyView>, UIAdaptivePresentationControllerDelegate {
        var onDisappearAfterDismissal: (() -> Void)?
        /// Presented over the tab view, which stays in the window, so VoiceOver must be kept out of it by hand.
        private weak var coveredView: UIView?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // The sheet (Reduce Motion, iPad) gets the same guard as the zoom's swipe-down.
            if modalPresentationStyle == .pageSheet { presentationController?.delegate = self }
        }

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            !NowPlayingZoomDismiss.isBlocked
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard modalPresentationStyle == .overFullScreen else { return }
            coveredView = presentingViewController?.view
            coveredView?.accessibilityElementsHidden = true
            UIAccessibility.post(notification: .screenChanged, argument: view)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            coveredView?.accessibilityElementsHidden = false
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // A swipe-down let go early cancels before this (and `viewDidAppear` hides the tab view again).
            if isBeingDismissed { onDisappearAfterDismissal?() }
        }
    }
}
