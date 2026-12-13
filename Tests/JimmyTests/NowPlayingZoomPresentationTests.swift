import SwiftUI
import UIKit
import XCTest
@testable import Jimmy

@MainActor
final class NowPlayingZoomPresentationTests: XCTestCase {
    private typealias Presenter = NowPlayingZoomPresenter<EmptyView>

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    /// A deep link can open Now Playing while another sheet is still leaving, and UIKit refuses that presentation
    /// without telling anyone. The refused controller must not be kept, or Now Playing never opens again.
    func testPresentingWhileASheetIsLeavingPresentsOnceItHasGone() async throws {
        let root = try makeRoot()
        let settings = UIViewController()
        await withCheckedContinuation { done in root.present(settings, animated: false) { done.resume() } }
        settings.dismiss(animated: true)

        let coordinator = Presenter.Coordinator()
        coordinator.wantsPresentation = true
        let nowPlaying = Presenter.HostingController(rootView: AnyView(EmptyView()))
        coordinator.present(nowPlaying, from: root)

        try await waitUntil { coordinator.presented != nil }
        XCTAssertIdentical(try XCTUnwrap(coordinator.presented), nowPlaying)
        XCTAssertIdentical(root.presentedViewController, nowPlaying)
        await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
    }

    /// A deep link that arrives while the chevron is closing Now Playing opens it again once it has closed, and the
    /// old close doesn't clear the new request.
    func testOpeningWhileClosingOpensAgainOnceClosed() async throws {
        let root = try makeRoot()
        let coordinator = Presenter.Coordinator()
        var dismissals = 0
        coordinator.onDismissed = { dismissals += 1 }

        coordinator.update(isPresented: true, from: root)
        let first = try XCTUnwrap(coordinator.presented)
        try await waitUntil { !first.isBeingPresented && root.transitionCoordinator == nil }

        coordinator.update(isPresented: false, from: root)
        XCTAssertTrue(first.isBeingDismissed)
        coordinator.update(isPresented: true, from: root)

        try await waitUntil { coordinator.presented.map { $0 !== first } ?? false }
        let reopened = try XCTUnwrap(coordinator.presented)
        XCTAssertIdentical(root.presentedViewController, reopened)
        XCTAssertEqual(dismissals, 0)
        await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
    }

    private func makeRoot() throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        return root
    }

    private struct TimedOut: Error {}

    /// Throws, failing the test, if `condition` isn't met within 5 seconds.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(5)
        while !condition() {
            guard Date.now < deadline else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
