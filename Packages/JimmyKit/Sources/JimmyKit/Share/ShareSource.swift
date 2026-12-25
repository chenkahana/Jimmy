import Foundation

/// Where a shared show or episode link points (Settings > Sharing).
public nonisolated enum ShareSource: String, CaseIterable, Identifiable, Sendable {
    case applePodcasts, spotify, rss

    public static let defaultsKey = "preferredShareSource"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .applePodcasts: "Apple Podcasts"
        case .spotify: "Spotify"
        case .rss: String(localized: "RSS / Publisher Site", bundle: .module)
        }
    }

    /// The saved choice, or RSS on a new install: it needs no lookup with another company.
    public static func stored(in defaults: UserDefaults = .standard) -> ShareSource {
        defaults.string(forKey: defaultsKey).flatMap(ShareSource.init(rawValue:)) ?? .rss
    }
}
