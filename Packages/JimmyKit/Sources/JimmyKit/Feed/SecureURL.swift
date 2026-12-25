import Foundation

/// iOS blocks plain `http` loads made with `URLSession` (feeds, artwork and downloads).
public nonisolated enum SecureURL {
    /// `url` with `http` replaced by `https`. An address with its own port is returned unchanged, because a
    /// server doesn't answer both kinds of request on one port.
    public static func upgraded(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http", url.port == nil || url.port == 80,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        components.scheme = "https"
        components.port = nil
        return components.url ?? url
    }
}
