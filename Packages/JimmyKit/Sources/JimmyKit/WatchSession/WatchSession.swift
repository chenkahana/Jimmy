import Foundation

/// The message format the phone and watch exchange over `WatchConnectivity`. Plain `Codable`
/// structs/enum, with no dependency on `WatchConnectivity` itself, so both targets — and these
/// tests — can use them without linking anything watch-session-specific.

/// Now-playing snapshot the phone pushes to the watch.
public nonisolated struct WatchNowPlaying: Sendable, Hashable, Codable {
    public var episodeID: UUID
    public var title: String
    public var showTitle: String?
    public var artworkURL: URL?
    public var position: TimeInterval
    public var duration: TimeInterval?
    public var isPlaying: Bool
    public var rate: Float

    public init(
        episodeID: UUID,
        title: String,
        showTitle: String? = nil,
        artworkURL: URL? = nil,
        position: TimeInterval,
        duration: TimeInterval? = nil,
        isPlaying: Bool,
        rate: Float
    ) {
        self.episodeID = episodeID
        self.title = title
        self.showTitle = showTitle
        self.artworkURL = artworkURL
        self.position = position
        self.duration = duration
        self.isPlaying = isPlaying
        self.rate = rate
    }
}

/// One row in the watch's Queue or Recent list.
public nonisolated struct WatchEpisodeSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var title: String
    public var showTitle: String?

    public init(id: UUID, title: String, showTitle: String? = nil) {
        self.id = id
        self.title = title
        self.showTitle = showTitle
    }
}

/// Everything the watch shows, pushed from the phone via `WCSession.updateApplicationContext`
/// (and sent in reply to the watch's own request for the current state).
public nonisolated struct WatchSessionState: Sendable, Hashable, Codable {
    public static let maxQueueCount = 50
    public static let maxRecentCount = 20

    public var nowPlaying: WatchNowPlaying?
    public var queue: [WatchEpisodeSummary]
    public var recent: [WatchEpisodeSummary]

    public init(
        nowPlaying: WatchNowPlaying? = nil,
        queue: [WatchEpisodeSummary] = [],
        recent: [WatchEpisodeSummary] = []
    ) {
        self.nowPlaying = nowPlaying
        self.queue = Array(queue.prefix(Self.maxQueueCount))
        self.recent = Array(recent.prefix(Self.maxRecentCount))
    }
}

/// A control message the watch sends to the phone, applied through `AppModel` the same way a tap
/// in the phone's own UI would be.
public nonisolated enum WatchCommand: Sendable, Hashable, Codable {
    case play
    case pause
    case skipForward
    case skipBackward
    case playEpisode(UUID)
    case removeFromQueue(UUID)
}

public nonisolated extension WatchSessionState {
    /// The key the phone stores the encoded state under in `WCSession`'s application context.
    static let contextKey = "state"

    /// The application context the phone publishes for this state.
    func applicationContext() throws -> [String: Any] {
        [Self.contextKey: try JSONEncoder().encode(self)]
    }
}

/// What the watch shows of the phone's state, and when it asks the phone for it. The watch's
/// `WCSessionDelegate` feeds it every event. It never polls, but it never depends on a single
/// delivery either: on activation it restores the last context the phone published (which
/// survives watch-app relaunches), and it asks the phone for the current state every time the
/// phone becomes reachable, not just once at activation, when the phone often isn't reachable yet.
public nonisolated struct WatchSessionSync: Sendable {
    public private(set) var state: WatchSessionState?
    public private(set) var isReachable = false

    public init() {}

    /// The session activated. Returns whether to ask the phone for its current state now.
    public mutating func activated(isReachable reachable: Bool, receivedContext: [String: Any]) -> Bool {
        receive(context: receivedContext)
        return reachabilityChanged(to: reachable)
    }

    /// Returns whether to ask the phone for its current state now: only when it just became reachable.
    public mutating func reachabilityChanged(to reachable: Bool) -> Bool {
        defer { isReachable = reachable }
        return reachable && !isReachable
    }

    /// An application context the phone pushed, or the one the session kept from earlier.
    public mutating func receive(context: [String: Any]) {
        if let data = context[WatchSessionState.contextKey] as? Data {
            receive(stateData: data)
        }
    }

    /// An encoded state: the phone's reply to a request, or a pushed context's payload.
    public mutating func receive(stateData: Data) {
        if let decoded = try? JSONDecoder().decode(WatchSessionState.self, from: stateData) {
            state = decoded
        }
    }
}
