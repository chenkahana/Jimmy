import Foundation

/// A podcast returned by Apple's iTunes Search or Lookup API.
nonisolated public struct PodcastDirectoryResult: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let author: String
    public let feedURL: URL
    public let artworkURL: URL?
    public let description: String?
    public let genre: String
    public let trackCount: Int

    public init(
        id: Int,
        title: String,
        author: String,
        feedURL: URL,
        artworkURL: URL?,
        description: String?,
        genre: String,
        trackCount: Int
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.feedURL = feedURL
        self.artworkURL = artworkURL
        self.description = description
        self.genre = genre
        self.trackCount = trackCount
    }
}

/// One entry from Apple's "top podcasts" chart feed — id, name, artist and artwork only, ahead
/// of the fuller `lookup(ids:)` metadata (feed URL, description, genre, ...).
nonisolated public struct PodcastDirectoryChartEntry: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let artistName: String
    public let artworkURL: URL?

    public init(id: Int, name: String, artistName: String, artworkURL: URL?) {
        self.id = id
        self.name = name
        self.artistName = artistName
        self.artworkURL = artworkURL
    }
}

/// One episode of a show, as Apple's Lookup API lists it.
nonisolated public struct PodcastDirectoryEpisode: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    /// The publisher's own GUID from the feed.
    public let guid: String?
    public let audioURL: URL?
    public let releaseDate: Date?
    /// The episode's page on podcasts.apple.com.
    public let url: URL
}

nonisolated public enum PodcastDirectoryError: Error, Sendable, Equatable {
    case invalidResponse
    case http(statusCode: Int)
}

/// Apple Podcasts search and top charts — the iTunes Search/Lookup API plus the marketing-tools
/// charts feed — for the Discover and Search screens and the Assistant's podcast search.
/// URLSession is injectable so tests can stub responses instead of hitting the network.
nonisolated public struct PodcastDirectory: Sendable {
    public static let timeout: TimeInterval = 15
    /// Each lookup request carries this many shows, so one slow answer never holds up the rest.
    static let lookupChunkSize = 10
    private static let chartsBaseURL = "https://rss.applemarketingtools.com/api/v2/us/podcasts"

    private let session: URLSession

    /// - Parameter session: Inject a session (e.g. one configured with a stub `URLProtocol`)
    ///   for testing. Defaults to a dedicated ephemeral session with `timeout` applied, not
    ///   `URLSession.shared`.
    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 8
            configuration.timeoutIntervalForResource = Self.timeout
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Searches Apple's podcast directory for `query`. A Hebrew query tries the Israeli store
    /// first (podcasts there are indexed more reliably there than in the global store), falling
    /// back to the global store if that comes back empty.
    public func search(query: String) async throws -> [PodcastDirectoryResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let encoded = Self.encodedTerm(trimmed)
        let containsHebrew = trimmed.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }

        var urlStrings = ["https://itunes.apple.com/search?term=\(encoded)&media=podcast&entity=podcast&limit=50"]
        if containsHebrew {
            urlStrings.insert(
                "https://itunes.apple.com/search?term=\(encoded)&media=podcast&entity=podcast&limit=50&country=IL",
                at: 0
            )
        }

        for urlString in urlStrings {
            guard let url = URL(string: urlString) else { continue }
            let results = try await fetchSearchResults(from: url)
            if !results.isEmpty {
                return results
            }
        }
        return []
    }

    /// `term` as a query value: `&`, `+`, `=` and `#` would otherwise end the term or turn into a
    /// space ("Fake & Co" searched as "Fake ").
    static func encodedTerm(_ term: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?/")
        return term.addingPercentEncoding(withAllowedCharacters: allowed) ?? term
    }

    /// Fetches the first `limit` entries of Apple's "top podcasts" chart (US store), in rank
    /// order, ahead of the richer `lookup(ids:)` metadata.
    public func topChartEntries(limit: Int = 50) async throws -> [PodcastDirectoryChartEntry] {
        // iTunes' own chart feed answers in well under a second. The marketing-tools host this
        // used to call first redirects to a second host that can hang until the timeout, which
        // is what made Discover time out; it stays as the fallback.
        if let entries = try? await iTunesChartEntries(limit: limit), !entries.isEmpty {
            return entries
        }
        return try await marketingToolsChartEntries(limit: limit)
    }

    private func iTunesChartEntries(limit: Int) async throws -> [PodcastDirectoryChartEntry] {
        guard let url = URL(string: "https://itunes.apple.com/us/rss/toppodcasts/limit=\(limit)/json") else {
            throw PodcastDirectoryError.invalidResponse
        }
        let (data, response) = try await fetch(url)
        try Self.validate(response)
        let decoded = try JSONDecoder().decode(ITunesChartResponse.self, from: data)
        return decoded.feed.entry.compactMap { entry in
            guard let id = Int(entry.id.attributes.id) else { return nil }
            let artwork = entry.images.last?.label.replacingOccurrences(of: "170x170bb", with: "600x600bb")
            return PodcastDirectoryChartEntry(
                id: id,
                name: entry.name.label,
                artistName: entry.artist.label,
                artworkURL: Self.highResArtworkURL(from: artwork)
            )
        }
    }

    private func marketingToolsChartEntries(limit: Int) async throws -> [PodcastDirectoryChartEntry] {
        guard let url = URL(string: "\(Self.chartsBaseURL)/top/\(limit)/podcasts.json") else {
            throw PodcastDirectoryError.invalidResponse
        }
        let (data, response) = try await fetch(url)
        try Self.validate(response)
        let decoded = try JSONDecoder().decode(AppleTopChartResponse.self, from: data)
        return decoded.feed.results.compactMap { result in
            guard let id = Int(result.id) else { return nil }
            return PodcastDirectoryChartEntry(
                id: id,
                name: result.name,
                artistName: result.artistName,
                artworkURL: Self.highResArtworkURL(from: result.artworkUrl100)
            )
        }
    }

    /// Looks up full metadata (feed URL, description, artwork, genre, ...) for podcasts by
    /// iTunes collection id.
    public func lookup(ids: [Int]) async throws -> [PodcastDirectoryResult] {
        try await lookup(ids: ids, onPartial: nil)
    }

    /// Looks up the shows in small parallel requests instead of one large one. `onPartial` gets every
    /// result so far each time a request lands, so a caller can paint early. Fails only when every
    /// request failed; a show whose request failed is left out.
    public func lookup(
        ids: [Int],
        onPartial: (@Sendable ([PodcastDirectoryResult]) async -> Void)?
    ) async throws -> [PodcastDirectoryResult] {
        guard !ids.isEmpty else { return [] }
        let chunks = stride(from: 0, to: ids.count, by: Self.lookupChunkSize).map {
            Array(ids[$0..<min($0 + Self.lookupChunkSize, ids.count)])
        }
        var all: [PodcastDirectoryResult] = []
        var firstError: Error?
        var succeeded = 0
        try await withThrowingTaskGroup(of: Result<[PodcastDirectoryResult], Error>.self) { group in
            for chunk in chunks {
                group.addTask { [self] in
                    let idList = chunk.map(String.init).joined(separator: ",")
                    guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(idList)&entity=podcast") else {
                        return .failure(PodcastDirectoryError.invalidResponse)
                    }
                    do { return .success(try await fetchSearchResults(from: url)) } catch { return .failure(error) }
                }
            }
            for try await outcome in group {
                switch outcome {
                case .success(let results):
                    succeeded += 1
                    all.append(contentsOf: results)
                    await onPartial?(all)
                case .failure(let error):
                    firstError = firstError ?? error
                }
            }
        }
        if succeeded == 0, let firstError { throw firstError }
        return all
    }

    /// The newest episodes Apple lists for a show: up to 200, the most the Lookup API returns.
    public func episodes(showID: Int) async throws -> [PodcastDirectoryEpisode] {
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(showID)&entity=podcastEpisode&limit=200") else {
            throw PodcastDirectoryError.invalidResponse
        }
        let (data, response) = try await fetch(url)
        try Self.validate(response)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ITunesEpisodeResponse.self, from: data).results.compactMap { result in
            // The first result is the show itself.
            guard result.kind == "podcast-episode", result.collectionId == showID,
                  let id = result.trackId, let title = result.trackName,
                  let page = result.trackViewUrl.flatMap(Self.episodePageURL) else { return nil }
            return PodcastDirectoryEpisode(
                id: id, title: title, guid: result.episodeGuid, audioURL: result.episodeUrl.flatMap { URL(string: $0) },
                releaseDate: result.releaseDate, url: page
            )
        }
    }

    /// An episode page always carries `i=<episode id>`; without it the link opens the show.
    private static func episodePageURL(_ string: String) -> URL? {
        guard var components = URLComponents(string: string), components.scheme == "https",
              components.host == "podcasts.apple.com",
              let episode = components.queryItems?.first(where: { $0.name == "i" }) else { return nil }
        components.queryItems = [episode]
        return components.url
    }

    // MARK: - Private

    private func fetchSearchResults(from url: URL) async throws -> [PodcastDirectoryResult] {
        let (data, response) = try await fetch(url)
        try Self.validate(response)
        let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
        return decoded.results.compactMap { result in
            guard let feedURL = result.feedUrl.flatMap(URL.init(string:)) else { return nil }
            return PodcastDirectoryResult(
                id: result.collectionId,
                title: result.collectionName,
                author: result.artistName,
                feedURL: feedURL,
                artworkURL: Self.bestArtworkURL(result),
                description: result.description,
                genre: result.primaryGenreName,
                trackCount: result.trackCount
            )
        }
    }

    /// One retry after a short pause for a dropped or timed-out connection, which on mobile data is
    /// usually the first request after a stall.
    private func fetch(_ url: URL) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(from: url)
        } catch let error as URLError
            where [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost].contains(error.code) {
            try await Task.sleep(nanoseconds: 400_000_000)
            return try await session.data(from: url)
        }
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw PodcastDirectoryError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw PodcastDirectoryError.http(statusCode: http.statusCode) }
    }

    /// Upgrades a `100x100` artwork URL to `600x600` where possible.
    private static func highResArtworkURL(from artworkString: String?) -> URL? {
        guard let artworkString, !artworkString.isEmpty else { return nil }
        let highRes = artworkString
            .replacingOccurrences(of: "100x100", with: "600x600")
            .replacingOccurrences(of: "/100/", with: "/600/")
        return URL(string: highRes) ?? URL(string: artworkString)
    }

    private static func bestArtworkURL(_ result: ITunesPodcastResult) -> URL? {
        let candidates = [result.artworkUrl600, result.artworkUrl100, result.artworkUrl60, result.artworkUrl30, result.artworkUrl]
        for candidate in candidates {
            if let candidate, !candidate.isEmpty, let url = URL(string: candidate) {
                return url
            }
        }
        return nil
    }
}

// MARK: - Wire format (iTunes Search/Lookup API and the marketing-tools charts feed)

private nonisolated struct ITunesSearchResponse: Codable {
    let results: [ITunesPodcastResult]
}

private nonisolated struct ITunesPodcastResult: Codable {
    let collectionId: Int
    let artistName: String
    let collectionName: String
    let feedUrl: String?
    let artworkUrl30: String?
    let artworkUrl60: String?
    let artworkUrl100: String?
    let artworkUrl600: String?
    let artworkUrl: String?
    let trackCount: Int
    let primaryGenreName: String
    let description: String?
}

private nonisolated struct ITunesEpisodeResponse: Decodable {
    let results: [Item]
    struct Item: Decodable {
        let kind: String?
        let collectionId: Int?
        let trackId: Int?
        let trackName: String?
        let trackViewUrl: String?
        let episodeGuid: String?
        let episodeUrl: String?
        let releaseDate: Date?
    }
}

private nonisolated struct ITunesChartResponse: Decodable {
    let feed: Feed
    struct Feed: Decodable { let entry: [Entry] }
    struct Entry: Decodable {
        let name: Label
        let artist: Label
        let images: [Label]
        let id: ID
        enum CodingKeys: String, CodingKey {
            case name = "im:name", artist = "im:artist", images = "im:image", id
        }
    }
    struct Label: Decodable { let label: String }
    struct ID: Decodable {
        let attributes: Attributes
        struct Attributes: Decodable {
            let id: String
            enum CodingKeys: String, CodingKey { case id = "im:id" }
        }
    }
}

private nonisolated struct AppleTopChartResponse: Codable {
    let feed: AppleTopChartFeed
}

private nonisolated struct AppleTopChartFeed: Codable {
    let results: [AppleTopChartResultEntry]
}

private nonisolated struct AppleTopChartResultEntry: Codable {
    let id: String
    let name: String
    let artistName: String
    let artworkUrl100: String?
}
