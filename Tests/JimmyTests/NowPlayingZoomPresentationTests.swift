import SwiftUI
import UIKit
import XCTest
@testable import Jimmy

@MainActor
final class NowPlayingZoomPresentationTests: XCTestCase {
    private typealias Presenter = NowPlayingZoomPresenter<EmptyView>

    /// A deep link can open Now Playing while another sheet is still leaving, and UIKit refuses that presentation
    /// without telling anyone. The refused controller must not be kept, or Now Playing never opens again.
    func testPresentingWhileASheetIsLeavingPresentsOnceItHasGone() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let settings = UIViewController()
        await withCheckedContinuation { done in root.present(settings, animated: false) { done.resume() } }
        settings.dismiss(animated: true)

        let coordinator = Presenter.Coordinator()
        coordinator.wantsPresentation = true
        let nowPlaying = Presenter.HostingController(rootView: AnyView(EmptyView()))
        coordinator.present(nowPlaying, from: root)

        let deadline = Date.now.addingTimeInterval(5)
        while coordinator.presented == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertIdentical(coordinator.presented, nowPlaying)
        XCTAssertIdentical(root.presentedViewController, nowPlaying)
        await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
    }
}
