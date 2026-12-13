#if DEBUG && targetEnvironment(simulator)
import Foundation
import JimmyKit

/// Proof-only entry point. No production binary, real library, network or media access.
struct ConanLibraryProof {
    enum Phase: String { case seed, refresh, reopen }
    let directory: URL
    let phase: Phase
    let unwrapped: Data
    let wrapped: Data
    static let feedURL = URL(string: "https://feeds.simplecast.com/dHoohVNH")!

    static func requested() throws -> Self? {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-conanLibraryProof") else { return nil }
        guard let rawID = process.environment["JIMMY_CONAN_PROOF_ID"],
              let id = UUID(uuidString: rawID),
              let rawPhase = process.environment["JIMMY_CONAN_PROOF_PHASE"],
              let phase = Phase(rawValue: rawPhase),
              let plain = process.environment["JIMMY_CONAN_PROOF_PLAIN"],
              let unwrapped = Data(base64Encoded: plain),
              let outer = process.environment["JIMMY_CONAN_PROOF_WRAPPED"],
              let wrapped = Data(base64Encoded: outer) else { throw URLError(.badURL) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ConanLibraryProof-\(id.uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return Self(directory: directory, phase: phase, unwrapped: unwrapped, wrapped: wrapped)
    }

    var databasePath: String { directory.appendingPathComponent("jimmy.db").path }

    func feedFetcher() -> FeedFetcher {
        ConanProofURLProtocol.response = phase == .seed ? unwrapped : wrapped
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConanProofURLProtocol.self]
        return FeedFetcher(session: URLSession(configuration: config))
    }

    func prepare(_ model: AppModel) async throws -> Int {
        guard let store = model.readyStore else { throw URLError(.cannotOpenFile) }
        let id = FeedIDs.generatePodcastID(from: Self.feedURL)
        switch phase {
        case .seed:
            guard try await store.episodes(podcastID: id).isEmpty else { throw URLError(.cannotCreateFile) }
            _ = try await model.subscribe(feedURL: Self.feedURL)
            let first = try await store.episodes(podcastID: id).first
            guard let first else { throw URLError(.cannotDecodeContentData) }
            try await store.saveProgress(JimmyKit.Progress(episodeID: first.id, position: 217))
            try await store.enqueue(first.id, at: 1)
        case .refresh:
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(10))
            while !model.podcasts.contains(where: { $0.id == id }) {
                guard clock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(30))
            }
            for _ in 0..<2 {
                await model.refresh(id)
                guard model.lastRefreshErrors[id] == nil else { throw URLError(.badServerResponse) }
            }
        case .reopen:
            break
        }
        let parsed = try FeedParser.parse(data: unwrapped, podcastID: id, feedURL: Self.feedURL)
        guard let first = parsed.episodes.first else { throw URLError(.cannotDecodeContentData) }
        let rows = try await store.episodes(podcastID: id)
        let expectedQueue = try await store.queue().map(\.id)
        let progress = try await store.progress(for: first.id)
        guard expectedQueue == [first.id], progress?.position == 217,
              rows.contains(where: { $0.id == first.id }) else { throw URLError(.cannotDecodeContentData) }
        #if DEBUG
        // Only the isolated fixture DB is re-read; never write evidence files on the user device.
        let ids = rows.map { $0.id.uuidString }.joined(separator: ",")
        print("CONAN_PROOF phase=\(phase.rawValue) rows=\(rows.count) ids=\(ids) queued=\(first.id) position=217")
        #endif
        return rows.count
    }
}

private final class ConanProofURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var data: Data?
    }
    nonisolated private static let box = Box()
    nonisolated static var response: Data? {
        get { box.lock.withLock { box.data } }
        set { box.lock.withLock { box.data = newValue } }
    }
    nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    nonisolated override func startLoading() {
        guard let url = request.url,
              url.absoluteString == "https://feeds.simplecast.com/dHoohVNH", let data = Self.response,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/rss+xml"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    nonisolated override func stopLoading() {}
}
#endif
