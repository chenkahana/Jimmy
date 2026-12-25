import Foundation

/// One feed to refresh: its podcast id (for stamping parsed episodes) and feed URL,
/// plus the conditional-GET validators from the last successful fetch, if any.
/// `Store.feedRefreshRequests(for:)` builds these for followed shows.
nonisolated public struct FeedRefreshRequest: Sendable {
    public var podcastID: UUID
    public var feedURL: URL
    public var etag: String?
    public var lastModified: String?
    /// `FeedParser.fingerprint(of:)` of the last document that was read completely.
    public var fingerprint: String?
    /// The new address an earlier refresh saw in the feed, if the show hasn't moved there.
    public var announcedURL: URL?
    /// False if the show was already refreshed today. While `feedURL` works, another address the show could
    /// move to is then left alone until tomorrow instead of holding up every refresh.
    public var isMoveDue: Bool
    /// `FeedURLNormalizer` keys of every stored show, so a show never moves onto another one's address.
    public var takenFeedKeys: Set<String>
    /// Where the show lived before, latest first. Read only if `feedURL` fails.
    public var formerURLs: [URL]
    /// The former addresses that the show left because they failed, latest first.
    public var failedURLs: [URL]
    /// GUIDs and audio addresses of the stored episodes, filled in for a show with former addresses. Someone
    /// else may have such an address now, so its feed counts only if it has one of these.
    public var knownItems: Set<String>

    public init(
        podcastID: UUID, feedURL: URL, etag: String? = nil, lastModified: String? = nil,
        fingerprint: String? = nil, announcedURL: URL? = nil, isMoveDue: Bool = true,
        takenFeedKeys: Set<String> = [], formerURLs: [URL] = [], failedURLs: [URL] = [], knownItems: Set<String> = []
    ) {
        self.podcastID = podcastID
        self.feedURL = feedURL
        self.etag = etag
        self.lastModified = lastModified
        self.fingerprint = fingerprint
        self.announcedURL = announcedURL
        self.isMoveDue = isMoveDue
        self.takenFeedKeys = takenFeedKeys
        self.formerURLs = formerURLs
        self.failedURLs = failedURLs
        self.knownItems = knownItems
    }
}

/// What happened for one feed that *did* get a response (as opposed to a network/parse failure).
nonisolated public enum FeedRefreshSuccess: Sendable {
    case notModified
    /// The server sent the whole document again and it is the one read last time.
    case unchanged(etag: String?, lastModified: String?)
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
    /// Identifies the document behind `.updated`. Nil if it should be read again next time.
    public var fingerprint: String?
    /// The feed's new address, which is where `.updated` was read from.
    public var movedTo: URL?
    /// True if `movedTo` is a former address, used again because the current one failed.
    public var isReturn: Bool

    public init(
        podcastID: UUID, result: Result<FeedRefreshSuccess, FeedRefreshError>,
        fingerprint: String? = nil, movedTo: URL? = nil, isReturn: Bool = false
    ) {
        self.podcastID = podcastID
        self.result = result
        self.fingerprint = fingerprint
        self.movedTo = movedTo
        self.isReturn = isReturn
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
            let isOffline = (error as? URLError)?.code == .notConnectedToInternet
            if !isOffline, let found = await findElsewhere(request, fetcher: fetcher) { return found }
            return FeedRefreshOutcome(podcastID: request.podcastID, result: .failure(.fetch(underlying: String(describing: error))))
        }

        guard case .fetched(let data, let etag, let lastModified, let permanentURL) = fetchResult else {
            return await moveIfDue(request, to: request.announcedURL, fetcher: fetcher)
                ?? FeedRefreshOutcome(podcastID: request.podcastID, result: .success(.notModified))
        }

        let ownKey = FeedURLNormalizer.key(for: request.feedURL)
        var newURL = permanentURL.flatMap { canMove(request, to: $0) ? $0 : nil }
        let fingerprint = FeedParser.fingerprint(of: data)
        if newURL == nil, fingerprint == request.fingerprint {
            return await moveIfDue(request, to: request.announcedURL, fetcher: fetcher)
                ?? FeedRefreshOutcome(podcastID: request.podcastID, result: .success(.unchanged(etag: etag, lastModified: lastModified)))
        }

        let parsed: ParsedFeed
        do {
            parsed = try FeedParser.parse(data: data, podcastID: request.podcastID, feedURL: newURL ?? request.feedURL)
        } catch {
            if let found = await findElsewhere(request, fetcher: fetcher) { return found }
            let feedError = error as? FeedError ?? .malformed(reason: String(describing: error))
            return FeedRefreshOutcome(podcastID: request.podcastID, result: .failure(.parse(feedError)))
        }

        if let announced = parsed.podcast.newFeedURL {
            // The new address names the old one: the two point at each other, so neither is the new one.
            if FeedURLNormalizer.key(for: announced) == ownKey { newURL = nil }
            let isDue = request.isMoveDue || announced != request.announcedURL
            if isDue, let moved = await move(request, to: announced, from: newURL, fetcher: fetcher) { return moved }
        }
        if newURL == nil,
           let moved = await moveIfDue(request, to: parsed.podcast.newFeedURL, hasTriedAnnounced: true, fetcher: fetcher) {
            return moved
        }
        guard !parsed.isPartial else {
            // Without validators, the next refresh reads the feed again.
            return FeedRefreshOutcome(podcastID: request.podcastID,
                                      result: .success(.updated(parsed, etag: nil, lastModified: nil)))
        }
        return FeedRefreshOutcome(
            podcastID: request.podcastID,
            result: .success(.updated(parsed, etag: etag, lastModified: lastModified)),
            fingerprint: fingerprint, movedTo: newURL
        )
    }

    /// False for another show's address, and for one that already failed this show: a redirect to a signed
    /// address that expires, for example. The feed is then read through the redirect and the show stays.
    private static func canMove(_ request: FeedRefreshRequest, to url: URL) -> Bool {
        !request.takenFeedKeys.contains(FeedURLNormalizer.key(for: url))
            && !request.failedURLs.map(FeedURLNormalizer.keyWithoutQuery).contains(FeedURLNormalizer.keyWithoutQuery(for: url))
    }

    /// The show's own address failed. Tries the new one its publisher announced, then where it lived before.
    private static func findElsewhere(_ request: FeedRefreshRequest, fetcher: FeedFetcher) async -> FeedRefreshOutcome? {
        guard !Task.isCancelled else { return nil }
        if let moved = await move(request, to: request.announcedURL, fetcher: fetcher) { return moved }
        for url in request.formerURLs.prefix(3) {
            if var found = await readFormer(url, request, fetcher: fetcher) {
                found.isReturn = true
                return found
            }
        }
        return nil
    }

    /// Once a day while the show's own address works: the announced new address, then the one the show left
    /// because it failed. That may have been a short outage, and the address used since may be an old copy.
    private static func moveIfDue(
        _ request: FeedRefreshRequest, to announced: URL?, hasTriedAnnounced: Bool = false, fetcher: FeedFetcher
    ) async -> FeedRefreshOutcome? {
        guard request.isMoveDue else { return nil }
        if !hasTriedAnnounced, let moved = await move(request, to: announced, fetcher: fetcher) { return moved }
        guard let left = request.failedURLs.first,
              announced.map(FeedURLNormalizer.key) != FeedURLNormalizer.key(for: left) else { return nil }
        return await readFormer(left, request, fetcher: fetcher)
    }

    private static func readFormer(
        _ url: URL, _ request: FeedRefreshRequest, fetcher: FeedFetcher
    ) async -> FeedRefreshOutcome? {
        guard case .fetched(let data, let etag, let lastModified, _)? =
                try? await fetcher.fetch(from: url, etag: nil, lastModified: nil),
              let parsed = try? FeedParser.parse(data: data, podcastID: request.podcastID, feedURL: url),
              !parsed.isPartial, parsed.hasItem(in: request.knownItems) else { return nil }
        return FeedRefreshOutcome(
            podcastID: request.podcastID,
            result: .success(.updated(parsed, etag: etag, lastModified: lastModified)),
            fingerprint: FeedParser.fingerprint(of: data), movedTo: url
        )
    }

    /// Reads the feed at the address its publisher announced, following further announcements. Nil if
    /// the show should stay where it is: nothing usable there, another show has it, or it leads back.
    private static func move(
        _ request: FeedRefreshRequest, to announced: URL?, from redirect: URL? = nil, fetcher: FeedFetcher
    ) async -> FeedRefreshOutcome? {
        var visited = Set([request.feedURL, redirect].compactMap { $0 }.map(FeedURLNormalizer.key))
        var best: FeedRefreshOutcome?
        var next = announced
        for _ in 0..<5 {
            guard let url = next.map({ SecureURL.upgraded(FeedURLNormalizer.fetchableURL(for: $0)) }),
                  url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else { return best }
            let key = FeedURLNormalizer.key(for: url)
            guard visited.insert(key).inserted else { return nil }
            guard !request.takenFeedKeys.contains(key),
                  case .fetched(let data, let etag, let lastModified, let permanentURL)? =
                    try? await fetcher.fetch(from: url, etag: nil, lastModified: nil) else { return best }

            let address = permanentURL ?? url
            let addressKey = FeedURLNormalizer.key(for: address)
            if addressKey != key {
                guard visited.insert(addressKey).inserted else { return nil }
                guard !request.takenFeedKeys.contains(addressKey) else { return best }
            }
            guard let parsed = try? FeedParser.parse(data: data, podcastID: request.podcastID, feedURL: address),
                  !parsed.isPartial else { return best }
            best = FeedRefreshOutcome(
                podcastID: request.podcastID,
                result: .success(.updated(parsed, etag: etag, lastModified: lastModified)),
                fingerprint: FeedParser.fingerprint(of: data), movedTo: address
            )
            guard let further = parsed.podcast.newFeedURL,
                  ![key, addressKey].contains(FeedURLNormalizer.key(for: further)) else { return best }
            next = further
        }
        return nil
    }
}
