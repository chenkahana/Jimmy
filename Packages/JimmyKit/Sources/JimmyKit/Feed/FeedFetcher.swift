import Foundation

/// The outcome of one conditional-GET feed fetch.
nonisolated public enum FeedFetchResult: Sendable, Equatable {
    /// Server returned 304 Not Modified — caller should keep using its cached data.
    case notModified
    /// Server returned a 2xx with a body, plus any new validators to persist. `permanentURL` is where the
    /// feed now lives, if the server said it moved for good.
    case fetched(data: Data, etag: String?, lastModified: String?, permanentURL: URL?)
}

nonisolated public enum FeedFetchError: Error, Sendable, Equatable {
    case invalidResponse
    case http(statusCode: Int)
    /// The address is plain `http`, which iOS blocks, and the same address over `https` doesn't work.
    case insecureAddress
}

extension FeedFetchError: LocalizedError {
    public nonisolated var errorDescription: String? {
        switch self {
        case .invalidResponse: String(localized: "The show's server sent an answer Jimmy can't read.", bundle: .module)
        case .http(let statusCode): String(localized: "The show's server answered with an error (\(statusCode)).", bundle: .module)
        case .insecureAddress: String(localized: "This show's address isn't secure, and there is no secure version of it.", bundle: .module)
        }
    }
}

/// Fetches a feed document over HTTP with conditional-GET support (`ETag` /
/// `Last-Modified`), so an unchanged feed costs a 304 instead of a full re-download.
nonisolated public struct FeedFetcher: Sendable {
    public static let timeout: TimeInterval = 15

    private let session: URLSession

    /// - Parameter session: Inject a session (e.g. one configured with a stub
    ///   `URLProtocol`) for testing. Defaults to a dedicated ephemeral session with
    ///   `timeout` applied, not `URLSession.shared`.
    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Self.timeout
            self.session = URLSession(configuration: configuration)
        }
    }

    public func fetch(from url: URL, etag: String?, lastModified: String?) async throws -> FeedFetchResult {
        var request = URLRequest(url: SecureURL.upgraded(url), timeoutInterval: Self.timeout)
        request.httpMethod = "GET"
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let wasUpgraded = request.url != url
        let redirects = FeedRedirects(from: url)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: redirects)
        } catch let error as URLError where redirects.refusedInsecure
            || Self.meansInsecure(error.code, wasUpgraded: wasUpgraded) {
            throw FeedFetchError.insecureAddress
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedFetchError.invalidResponse
        }

        if httpResponse.statusCode == 304 {
            return .notModified
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            // A server without https for this host often answers from some other site.
            if wasUpgraded, [403, 404, 421].contains(httpResponse.statusCode) {
                throw FeedFetchError.insecureAddress
            }
            throw FeedFetchError.http(statusCode: httpResponse.statusCode)
        }

        return .fetched(
            data: data,
            etag: httpResponse.value(forHTTPHeaderField: "ETag"),
            lastModified: httpResponse.value(forHTTPHeaderField: "Last-Modified"),
            permanentURL: redirects.permanentURL
        )
    }

    private static func meansInsecure(_ code: URLError.Code, wasUpgraded: Bool) -> Bool {
        switch code {
        case .appTransportSecurityRequiresSecureConnection:
            true
        case .cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            wasUpgraded
        default:
            false
        }
    }
}

/// Keeps redirects on `https`, and notes the address reached by permanent redirects alone.
private nonisolated final class FeedRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let originKey: String
    private var permanent: URL?
    private var isPermanentSoFar = true
    private var refused = false

    init(from url: URL) { originKey = FeedURLNormalizer.key(for: url) }

    /// Nil when the feed only moved to another spelling of the same address.
    var permanentURL: URL? {
        lock.withLock { permanent.flatMap { FeedURLNormalizer.key(for: $0) == originKey ? nil : $0 } }
    }
    var refusedInsecure: Bool { lock.withLock { refused } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let target = request.url else { return completionHandler(request) }
        var next = request
        let secure = SecureURL.upgraded(target)
        next.url = secure
        // The secure address only sends readers back to the insecure one.
        let isLoop = secure != target && secure == response.url
        lock.withLock {
            refused = refused || isLoop
            isPermanentSoFar = isPermanentSoFar && [301, 308].contains(response.statusCode)
            guard isPermanentSoFar else { return }
            permanent = secure
            // The saved validators describe the old address. The new one has to answer in full before a show moves to it.
            if FeedURLNormalizer.key(for: secure) != originKey {
                next.setValue(nil, forHTTPHeaderField: "If-None-Match")
                next.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
            }
        }
        if isLoop { task.cancel() }
        completionHandler(isLoop ? nil : next)
    }
}
