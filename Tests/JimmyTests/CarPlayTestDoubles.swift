import CarPlay
@testable import Jimmy

/// Stands in for `CPInterfaceController`. By default it answers a root request right away; set
/// `holdsRootAnswer` to answer later with `answerRoot`, the way a real car does.
@MainActor
final class FakeInterfaceController: CarPlayInterfaceControlling {
    let nowPlaying = CPListTemplate(title: "Now Playing stand-in", sections: [])
    var acceptsRoot = true
    var holdsRootAnswer = false
    /// Holds each push until the test opens it.
    var pushGate: Gate?
    private(set) var rootRequests: [CPTemplate] = []
    private(set) var templates: [CPTemplate] = []
    private(set) var pushes: [CPTemplate] = []
    private var pendingRootAnswer: (@MainActor @Sendable (Bool, (any Error)?) -> Void)?
    var topTemplate: CPTemplate? { templates.last }

    func installRoot(_ root: CPTemplate, completion: @escaping @MainActor @Sendable (Bool, (any Error)?) -> Void) {
        rootRequests.append(root)
        templates = [root]
        pendingRootAnswer = completion
        if !holdsRootAnswer { answerRoot(installed: acceptsRoot) }
    }

    func answerRoot(installed: Bool, error: (any Error)? = nil) {
        guard let answer = pendingRootAnswer else { return }
        pendingRootAnswer = nil
        answer(installed, error)
    }

    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool) async throws -> Bool {
        await pushGate?.wait()
        pushes.append(templateToPush)
        templates.append(templateToPush)
        return true
    }

    /// What CarPlay does when the driver taps a tab.
    func select(_ tab: CPTemplate) {
        guard let root = templates.first as? CPTabBarTemplate else { return }
        root.delegate?.tabBarTemplate(root, didSelect: tab)
    }

    func fill(toDepth depth: Int) {
        while templates.count < depth {
            templates.append(CPListTemplate(title: "Filler", sections: []))
        }
    }
}

/// Holds async calls until the test opens it, and lets the test wait until the first call arrived.
@MainActor
final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrival: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    func wait() async {
        hasArrived = true
        arrival?.resume()
        arrival = nil
        await withCheckedContinuation { waiters.append($0) }
    }

    func untilWaiting() async {
        guard !hasArrived else { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func open() {
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
