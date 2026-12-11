import CarPlay

/// Owns the one live `CarPlaySession`. Each connect starts a fresh session with its own templates
/// and observations; the previous one, if CarPlay never told us it disconnected, is ended first so
/// its late callbacks can't touch the new interface controller. All sessions share one `playOrder`,
/// so a tap from a new connection never loads before one the old connection already started.
@MainActor
final class CarPlayManager {
    static let shared = CarPlayManager()

    private(set) var session: CarPlaySession?
    private let playOrder = CarPlayPlayOrder()
    private let makeSession: (any CarPlayInterfaceControlling, CarPlayPlayOrder) -> CarPlaySession

    init(
        makeSession: @escaping (any CarPlayInterfaceControlling, CarPlayPlayOrder) -> CarPlaySession = {
            CarPlaySession(interfaceController: $0, playOrder: $1)
        }
    ) {
        self.makeSession = makeSession
    }

    /// Called from `didConnect`. Asks CarPlay for the root template before returning, as CarPlay
    /// requires; the session handles CarPlay's answer when it arrives.
    func connect(_ interfaceController: any CarPlayInterfaceControlling) {
        session?.end()
        let session = makeSession(interfaceController, playOrder)
        self.session = session
        session.start()
    }

    func disconnect(_ interfaceController: any CarPlayInterfaceControlling) {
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
    /// Sends `root` to CarPlay before returning. `completion` runs later on the main actor with
    /// whether CarPlay presented it.
    func installRoot(_ root: CPTemplate, completion: @escaping @MainActor @Sendable (Bool, (any Error)?) -> Void)
    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool) async throws -> Bool
}

extension CPInterfaceController: CarPlayInterfaceControlling {
    func installRoot(_ root: CPTemplate, completion: @escaping @MainActor @Sendable (Bool, (any Error)?) -> Void) {
        // Apple doesn't say which thread calls back, so hop to the main actor explicitly.
        setRootTemplate(root, animated: false) { @Sendable installed, error in
            Task { @MainActor in completion(installed, error) }
        }
    }
}
