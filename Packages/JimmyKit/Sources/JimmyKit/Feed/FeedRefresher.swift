import Foundation

/// One feed to refresh: its podcast id (for stamping parsed episodes) and feed URL,
/// plus the conditional-GET validators from the last successful fetch, if any.
nonisolated public struct FeedRefreshRequest: Sendable {
    public var podcastID: UUID
    public var feedURL: URL
    public var etag: String?
    public var lastModified: String?

    public init(podcastID: UUID, feedURL: URL, etag: String? = nil, lastModified: String? = nil) {
        self.podcastID = podcastID
        self.feedURL = feedURL
        self.etag = etag
        self.lastModified = lastModified
    }
}

/// What happened for one feed that *did* get a response (as opposed to a network/parse failure).
nonisolated public enum FeedRefreshSuccess: Sendable {
    case notModified
    case updated(ParsedFeed, etag: String?, lastModified: String?)
}

/// Why one feed's refresh failed. Wraps the underlying error's description rather than
/// the error itself so this stays `Sendable` regardless of what `URLSession` throws.
nonisolated public enum FeedRefreshError: Error, Sendable {
    case fetch(underlying: String)
    case parse(FeedError)
}

/// The result for a single feed out of a batch refresh.
nonisolated public struct FeedRefreshOutcome: Sendable {
    public var podcastID: UUID
    public var result: Result<FeedRefreshSuccess, FeedRefreshError>

    public init(podcastID: UUID, result: Result<FeedRefreshSuccess, FeedRefreshError>) {
        self.podcastID = podcastID
        self.result = result
    }
}

/// A batch accepted by the existing concurrent workers, or a completed feed.
nonisolated public enum FeedRefreshEvent: Sendable {
    case dispatched([UUID])
    case outcome(FeedRefreshOutcome)
}

/// Refreshes many feeds concurrently, capped at a fixed number of fetches in flight,
/// so one slow or huge feed can't starve the rest and a user with hundreds of
/// subscriptions doesn't open hundreds of sockets at once. One feed failing (network
/// error or malformed XML) never fails or blocks any other feed in the batch.
nonisolated public enum FeedRefresher {
    public static let maxConcurrentFetches = 6

    public static func refresh(
        _ requests: [FeedRefreshRequest],
        fetcher: FeedFetcher = FeedFetcher()
    ) async -> [FeedRefreshOutcome] {
        var results: [FeedRefreshOutcome] = []
        results.reserveCapacity(requests.count)
        for await outcome in outcomes(requests, fetcher: fetcher) { results.append(outcome) }
        return results
    }

    /// Yields each feed as soon as it finishes. Callers that save episodes should use this
    /// instead of waiting for the slowest subscription before making new episodes visible.
    public static func outcomes(
        _ requests: [FeedRefreshRequest],
        fetcher: FeedFetcher = FeedFetcher()
    ) -> AsyncStream<FeedRefreshOutcome> {
        stream(requests, fetcher: fetcher) { event in
            guard case .outcome(let outcome) = event else { return nil }
            return outcome
        }
    }

    public static func events(
        _ requests: [FeedRefreshRequest],
        fetcher: FeedFetcher = FeedFetcher()
    ) -> AsyncStream<FeedRefreshEvent> {
        stream(requests, fetcher: fetcher) { $0 }
    }

    private static func stream<Element: Sendable>(
        _ requests: [FeedRefreshRequest], fetcher: FeedFetcher,
        transform: @escaping @Sendable (FeedRefreshEvent) -> Element?
    ) -> AsyncStream<Element> {
        AsyncStream { continuation in
            let worker = Task {
                defer { continuation.finish() }
                await withTaskGroup(of: FeedRefreshOutcome.self) { group in
                    var remaining = requests[...]
                    func emit(_ event: FeedRefreshEvent) {
                        if let element = transform(event) { continuation.yield(element) }
                    }

                    func dispatch(upTo count: Int) {
                        guard !remaining.isEmpty, !Task.isCancelled else { return }
                        let batch = remaining.prefix(count)
                        remaining = remaining.dropFirst(batch.count)
                        for next in batch {
                            group.addTask { await refreshOne(next, fetcher: fetcher) }
                        }
                        emit(.dispatched(batch.map(\.podcastID)))
                    }

                    dispatch(upTo: maxConcurrentFetches)
                    while let outcome = await group.next() {
                        if Task.isCancelled { break }
                        emit(.outcome(outcome))
                        dispatch(upTo: 1)
                    }
                }
            }
            continuation.onTermination = { @Sendable _ in worker.cancel() }
        }
    }

    private static func refreshOne(_ request: FeedRefreshRequest, fetcher: FeedFetcher) async -> FeedRefreshOutcome {
        let fetchResult: FeedFetchResult
        do {
            fetchResult = try await fetcher.fetch(from: request.feedURL, etag: request.etag, lastModified: request.lastModified)
        } catch {
            return FeedRefreshOutcome(podcastID: request.podcastID, result: .failure(.fetch(underlying: String(describing: error))))
        }

        switch fetchResult {
        case .notModified:
            return FeedRefreshOutcome(podcastID: request.podcastID, result: .success(.notModified))

        case .fetched(let data, let etag, let lastModified):
            do {
                let parsed = try FeedParser.parse(data: data, podcastID: request.podcastID, feedURL: request.feedURL)
                return FeedRefreshOutcome(
                    podcastID: request.podcastID,
                    result: .success(.updated(parsed, etag: etag, lastModified: lastModified))
                )
            } catch let feedError as FeedError {
                return FeedRefreshOutcome(podcastID: request.podcastID, result: .failure(.parse(feedError)))
            } catch {
                return FeedRefreshOutcome(
                    podcastID: request.podcastID,
                    result: .failure(.parse(.malformed(reason: String(describing: error))))
                )
            }
        }
    }
}
