import Foundation
import JimmyKit
import Synchronization

#if DEBUG
@MainActor
enum ExactFeedProof {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-exactFeedRefreshProof") }
    static let url = URL(string: "https://exact-feed-proof.invalid/feed.xml")!

    static func makeFetcher() -> FeedFetcher {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StagedFeedURLProtocol.self]
        return FeedFetcher(session: URLSession(configuration: configuration))
    }

    static func seedAndNavigate(model: AppModel) async {
        let podcast: JimmyKit.Podcast
        do {
            podcast = try await model.subscribe(feedURL: url)
        } catch {
            assertionFailure("Fixture could not seed: \(error)")
            return
        }
        let newDeadline = Date().addingTimeInterval(10)
        while !model.podcasts.contains(where: { $0.id == podcast.id }), Date() < newDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if ProcessInfo.processInfo.arguments.contains("-proofOpenFollowedShow") {
            DeepLinkRouter.shared.navigate(to: .podcast(podcast.id))
        } else {
            DeepLinkRouter.shared.navigate(to: .library)
        }
    }
}

private nonisolated final class StagedFeedURLProtocol: URLProtocol {
    private static let requestCount = Mutex(0)

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "exact-feed-proof.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let requestNumber = Self.requestCount.withLock { count in count += 1; return count }
        let version = requestNumber == 1 ? "before" : "after"
        guard let fixtureURL = Bundle.main.url(forResource: "Proof-\(version)", withExtension: "xml"),
              let data = try? Data(contentsOf: fixtureURL), let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                              headerFields: ["Cache-Control": "max-age=180"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
