import Foundation
import JimmyKit

/// Parses jimmy:// URLs and dispatches navigation to the correct tab/view
final class DeepLinkRouter {
    static let shared = DeepLinkRouter()
    private init() {}

    // MARK: - URL Parsing

    /// Parse a URL into a DeepLink destination.
    /// Supports:
    ///   jimmy://queue
    ///   jimmy://library
    ///   jimmy://discover
    ///   jimmy://settings
    ///   jimmy://nowplaying
    ///   jimmy://episode/<uuid>
    ///   jimmy://podcast/<uuid>
    ///   jimmy://subscribe?url=<feed_url>
    func parse(url: URL) -> DeepLink? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "jimmy" else { return nil }

        let host = url.host?.lowercased() ?? ""
        let pathComponents = url.pathComponents.filter { $0 != "/" }

        switch host {
        case "queue":
            return .queue
        case "library":
            return .library
        case "discover", "search":
            return .discover
        case "settings":
            return .settings
        case "nowplaying", "now-playing":
            return .nowPlaying
        case "episode":
            if let idString = pathComponents.first, let id = UUID(uuidString: idString) {
                return .episode(id)
            }
        case "podcast":
            if let idString = pathComponents.first, let id = UUID(uuidString: idString) {
                return .podcast(id)
            }
        case "subscribe":
            return .subscribe(feedURL(in: url))
        default:
            break
        }

        // Links that name a feed under any other host have always followed it too.
        return feedURL(in: url).map { .subscribe($0) }
    }

    private func feedURL(in link: URL) -> URL? {
        let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems
        guard let text = items?.first(where: { $0.name == "url" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text).map(FeedURLNormalizer.fetchableURL(for:)),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url
    }

    // MARK: - Navigation Dispatch

    /// Navigate to a deep link destination
    @MainActor
    func navigate(to deepLink: DeepLink) {
        switch deepLink {
        case .queue:
            ShellStore.shared.navigate(to: .queue)
        case .library:
            ShellStore.shared.navigate(to: .library)
        case .discover:
            ShellStore.shared.navigate(to: .discover(query: nil))
        case .settings:
            ShellStore.shared.navigate(to: .settings)
        case .nowPlaying:
            ShellStore.shared.present(.nowPlaying)
        case .episode(let id):
            ShellStore.shared.navigate(to: .episode(id))
        case .podcast(let id):
            ShellStore.shared.navigate(to: .podcast(id))
        case .subscribe(let feedURL):
            // Library is where the show lands, so nothing should stay on top of it.
            ShellStore.shared.sheet = nil
            ShellStore.shared.clearPresentation()
            ShellStore.shared.navigate(to: .library)
            Task { await LinkFollower.shared.follow(feedURL) }
        }
    }
}
