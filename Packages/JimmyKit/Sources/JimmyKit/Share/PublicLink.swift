import Foundation

/// Decides which URLs are safe to hand to someone else.
public nonisolated enum PublicLink {
    private static let secretNames = ["auth", "token", "key", "secret", "sig", "password", "pass", "pwd", "jwt", "session",
        "apikey", "accesskey", "sid", "uid", "userid", "email", "signature", "credential", "member", "subscriber"]
    private static let privateHosts = [
        "supercast.com", "supercast.tech", "supportingcast.fm", "subscribers.transistor.fm", "glow.fm", "memberful.com"
    ]
    private static let mediaExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "ogg", "oga", "opus", "wav", "flac", "mp4", "m4v", "mov", "m3u8"
    ]

    /// `url` if it is a web address with nothing in it that looks like a personal credential.
    /// It errs toward refusing: a refused public link costs a choice, a leaked private one can't
    /// be taken back.
    public static func shareable(_ url: URL?) -> URL? {
        guard let url = url?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), isPublicHost(host),
              !privateHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        let parts = url.path.lowercased().split(separator: "/")
        guard !parts.contains("private"), !parts.contains(where: { $0.hasPrefix("eyj") && $0.count > 20 }) else { return nil }
        if host == "patreon.com" || host.hasSuffix(".patreon.com"), parts.first == "rss" { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard !query.contains(where: { isSecret(name: $0.name, value: $0.value ?? "") }) else { return nil }
        return url
    }

    /// A shareable web page: not a media file, and not `audioURL` itself.
    public static func page(_ url: URL?, audioURL: URL? = nil) -> URL? {
        guard let url = shareable(url), url != audioURL?.absoluteURL,
              !mediaExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    /// The same address whether it's http or https, or ends in a slash.
    static func key(_ url: URL) -> String {
        var key = FeedURLNormalizer.key(for: url)
        if key.hasSuffix("/") { key.removeLast() }
        return key.hasPrefix("http://") ? "https://" + key.dropFirst("http://".count) : key
    }

    private static func isPublicHost(_ host: String) -> Bool {
        host.contains(".") && !host.hasSuffix(".local") && !host.hasSuffix(".localhost")
            && host.contains(where: \.isLetter) && !host.contains(":")
    }

    private static func isSecret(name: String, value: String) -> Bool {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter })
        if words.contains(where: { word in secretNames.contains { word == $0 || (word.count > $0.count && $0.count > 3 && word.hasSuffix($0)) } }) {
            return true
        }
        // A long run of letters and digits is more likely a personal key than a page name.
        return value.count >= 20 && value.contains(where: \.isNumber) && value.contains(where: \.isLetter)
            && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

/// A public Spotify show or episode link.
public nonisolated enum SpotifyLink {
    public enum Kind: String, Sendable { case show, episode }

    /// `url` without tracking parameters if it's an `open.spotify.com` link of `kind`, else nil.
    public static func url(_ url: URL?, kind: Kind) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "open.spotify.com",
              url.user == nil, url.password == nil else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        if parts.first?.hasPrefix("intl-") == true { parts.removeFirst() }
        guard parts.count == 2, parts[0] == kind.rawValue, parts[1].count == 22,
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return URL(string: "https://open.spotify.com/\(kind.rawValue)/\(parts[1])")
    }
}
