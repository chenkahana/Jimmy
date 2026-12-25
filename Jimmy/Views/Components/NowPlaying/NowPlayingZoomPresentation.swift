import SwiftUI
import UIKit

/// Now Playing grows out of the mini player and shrinks back into it.
///
/// SwiftUI's `matchedTransitionSource` reads the tab bar accessory's frame in the wrong place (36 pt off with the
/// tab bar at full size, far more once it minimizes), so the zoom landed beside the pill and then jumped. This
/// presents through UIKit's zoom transition instead, with the pill's own view as the source: UIKit reads its frame
/// when opening, wherever the tab bar has put it. Closing uses a single artwork view that follows the finger
/// into the mini player. Under Reduce Motion, and on iPad, Now Playing opens as a standard sheet.
extension View {
    /// `onDismiss` runs once it has gone from the screen, however it was closed. Read `isPresented` in `body`, so SwiftUI tracks it.
    func nowPlayingZoomPresentation<Content: View>(
        isPresented: Bool,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        background(NowPlayingZoomPresenter(isPresented: isPresented, onDismiss: onDismiss, content: content))
    }

    /// Marks this view as the shape Now Playing zooms out of and back into. Put it on the mini player.
    func nowPlayingZoomSource() -> some View {
        background(NowPlayingZoomSourceAnchor().accessibilityHidden(true))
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

    /// Empty and pill-shaped: UIKit takes the zoom's start and end corners from the source view's.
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
            layer.cornerRadius = bounds.height / 2
        }
    }
}

struct NowPlayingZoomPresenter<Content: View>: UIViewControllerRepresentable {
    @Environment(\.nowPlayingCoverCollapse) private var collapse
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
        coordinator.makeController = { [content, collapse] in Self.makeController(content: content, collapse: collapse) }
        coordinator.presented?.rootView = AnyView(content().font(.jimmy(.body)))
        coordinator.update(isPresented: isPresented, from: presenter)
    }

    private static func makeController(content: () -> Content, collapse: NowPlayingCoverCollapse?) -> HostingController {
        let controller = HostingController(rootView: AnyView(content().font(.jimmy(.body))))
        controller.coverCollapse = collapse
        // Jimmy runs on iPad as an iPhone app (idiom .phone), where full screen puts the close button under the
        // window controls, so iPad keeps the sheet.
        if UIAccessibility.isReduceMotionEnabled || UIDevice.current.model.hasPrefix("iPad") {
            controller.modalPresentationStyle = .pageSheet
        } else {
            // Over, not instead of, the tab view: it stays in the window, so SwiftUI keeps updating it (the close
            // button's state change reaches this presenter) and the pill is laid out where it will be on close.
            controller.modalPresentationStyle = .overFullScreen
            let options = UIViewController.Transition.ZoomOptions()
            options.interactiveDismissShouldBegin = { _ in collapse == nil && !NowPlayingZoomDismiss.isBlocked }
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
            let isCancelled = wantsPresentation && !isPresented && presented == nil
            wantsPresentation = isPresented
            if let presented {
                if !isPresented {
                    closeRequested = true
                    if !presented.isBeingDismissed { presented.requestClose() }
                }
            } else if isPresented {
                present(newController(), from: presenter)
            } else if isCancelled {
                // Closed before UIKit ever showed it, so nothing else will report that it has gone.
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.wantsPresentation else { return }
                    self.onDismissed?()
                }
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
                if !wantsPresentation { controller.requestClose() }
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

    final class HostingController: UIHostingController<AnyView>, UIAdaptivePresentationControllerDelegate,
        UIGestureRecognizerDelegate {
        var onDisappearAfterDismissal: (() -> Void)?
        /// Presented over the tab view, which stays in the window, so VoiceOver must be kept out of it by hand.
        private weak var coveredView: UIView?
        var coverCollapse: NowPlayingCoverCollapse?
        private var flight: NowPlayingCoverCollapse.Flight?
        private var progress: CGFloat = 0
        private var settling = false
        /// A close asked for while a cancelled swipe was still settling back.
        private var closeAfterSettling = false
        private var reportedDismissal = false
        private lazy var collapsePan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            return pan
        }()

        func requestClose() {
            guard !settling else { closeAfterSettling = true; return }
            if flight == nil { flight = modalPresentationStyle == .overFullScreen ? coverCollapse?.start(in: self) : nil }
            guard flight != nil else { dismiss(animated: true); return }
            completeCollapse(commit: true)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === collapsePan, !settling, !NowPlayingZoomDismiss.isBlocked else { return false }
            let v = collapsePan.velocity(in: view)
            let y = collapsePan.location(in: view).y
            // Allow the cover and header to start the gesture, leaving player controls and the
            // horizontal scrubber below them to their own gestures.
            return v.y > abs(v.x) && y < view.bounds.height * 0.50
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                flight = coverCollapse?.start(in: self)
                progress = 0
            case .changed:
                progress = min(1, max(0, pan.translation(in: view).y / (flight?.fingerTravel ?? 360)))
                flight?.apply(progress, content: view)
            case .ended:
                let commit = progress > 0.35 || (progress > 0.08 && pan.velocity(in: view).y > 650)
                if flight == nil, commit { dismiss(animated: true) }
                else { completeCollapse(commit: commit) }
            case .cancelled, .failed:
                completeCollapse(commit: false)
            default:
                break
            }
        }

        private func completeCollapse(commit: Bool) {
            guard let flight, !settling else { return }
            settling = true
            let target: CGFloat = commit ? 1 : 0
            let duration = max(0.12, 0.26 * Double(abs(target - progress)))
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                flight.apply(target, content: self.view)
            } completion: { [weak self] _ in
                guard let self else { flight.hero.removeFromSuperview(); return }
                if commit {
                    self.dismiss(animated: false) {
                        self.clearFlight()
                        self.reportDismissal()
                    }
                } else {
                    self.clearFlight()
                    if self.closeAfterSettling {
                        self.closeAfterSettling = false
                        self.requestClose()
                    }
                }
            }
        }

        private func clearFlight() {
            flight?.hero.removeFromSuperview()
            flight = nil
            progress = 0
            settling = false
            view.alpha = 1
            coverCollapse?.restore()
        }

        private func reportDismissal() {
            guard !reportedDismissal else { return }
            reportedDismissal = true
            onDisappearAfterDismissal?()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if modalPresentationStyle == .pageSheet {
                // Reduce Motion and iPad retain the native sheet gesture.
                presentationController?.delegate = self
            } else if coverCollapse != nil, collapsePan.view == nil {
                view.addGestureRecognizer(collapsePan)
            }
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
            if isBeingDismissed && !settling { reportDismissal() }
        }
    }
}
