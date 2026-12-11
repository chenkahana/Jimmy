import CarPlay

/// Owns the one live `CarPlaySession`. Each connect starts a fresh session with its own templates
/// and observations; the previous one, if CarPlay never told us it disconnected, is ended first so
/// its late callbacks can't touch the new interface controller.
@MainActor
final class CarPlayManager {
    static let shared = CarPlayManager()

    private(set) var session: CarPlaySession?

    private init() {}

    func connect(_ interfaceController: CPInterfaceController) {
        session?.end()
        let session = CarPlaySession(interfaceController: interfaceController)
        self.session = session
        Task { await session.start() }
    }

    func disconnect(_ interfaceController: CPInterfaceController) {
        guard let session, session.interfaceController === interfaceController else { return }
        session.end()
        self.session = nil
    }
}

/// The part of `CPInterfaceController` a session uses, so tests can drive a session without a car.
@MainActor
protocol CarPlayInterfaceControlling: AnyObject {
    var templates: [CPTemplate] { get }
    var topTemplate: CPTemplate? { get }
    func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool) async throws -> Bool
    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool) async throws -> Bool
}

extension CPInterfaceController: CarPlayInterfaceControlling {}
