import Foundation
import JimmyKit
import Observation
import os

/// Runs one import end to end and reports it as it goes: finds each show's feed, subscribes
/// (six at a time), then writes played state and progress and fills the Queue with what the
/// listener was in the middle of. The onboarding screens and Settings both drive this.
@Observable
@MainActor
final class LibraryImportSession {
    enum Phase: Equatable {
        case idle
        case reading
        case addingShows
        case importingHistory
        case finished
        case failed(String)
    }

    struct ShowRow: Identifiable, Equatable {
        let id: Int
        var title: String
        var artworkURL: URL?
        var state: ImportShowState
    }

    private(set) var phase: Phase = .idle
    private(set) var rows: [ShowRow] = []
    private(set) var playedCount = 0
    private(set) var inProgressCount = 0
    private(set) var queuedCount = 0

    var addedCount: Int { rows.count { $0.state == .added } }
    var notFoundCount: Int { rows.count { $0.state == .notFound } }
    var doneCount: Int { rows.count { $0.state == .added || $0.state == .notFound } }
    var isRunning: Bool { [.reading, .addingShows, .importingHistory].contains(phase) }

    /// How many in-progress or saved episodes go to the Queue at most.
    static let queueLimit = 10
    private static let concurrentShows = 6
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "LibraryImport")

    private let directory = PodcastDirectory()

    /// Reads and imports the files a listener picked or shared (several at once for Spotify's
    /// data download).
    func run(files: [URL], model: AppModel) async {
        phase = .reading
        let (combined, unreadable) = await Self.read(files)
        if combined.isEmpty {
            phase = .failed(unreadable > 0
                ? String(localized: "Jimmy couldn't read that file. Choose an OPML file or your app's export.")
                : String(localized: "That file has no shows in it."))
            return
        }
        await run(combined, model: model)
    }

    /// Reads and parses every file off the main actor: a Spotify extended history runs to
    /// tens of megabytes.
    private nonisolated static func read(_ files: [URL]) async -> (ImportResult, unreadable: Int) {
        await Task.detached(priority: .userInitiated) {
            var combined = ImportResult(feeds: [], skipped: [])
            var unreadable = 0
            for file in files {
                let hasAccess = file.startAccessingSecurityScopedResource()
                defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: file), let result = try? ImportFile.parse(data: data) else {
                    unreadable += 1
                    continue
                }
                combined = combined.merged(with: result)
            }
            return (combined, unreadable)
        }.value
    }

    /// Imports whatever `fetch` returns (Spotify's library, after sign-in), reading meanwhile.
    func run(fetching fetch: () async throws -> ImportResult, model: AppModel) async {
        phase = .reading
        do {
            let result = try await fetch()
            guard !result.isEmpty else {
                phase = .failed(String(localized: "There are no saved shows in that account."))
                return
            }
            await run(result, model: model)
        } catch {
            phase = .failed(String(localized: "Couldn't reach Spotify. Check your connection and try again."))
        }
    }

    /// Imports feed and show links pasted from Shortcuts, Apple Podcasts or anywhere else.
    /// `fromShortcut`: the Apple Podcasts shortcut's hand-off, one show per line (see `LinkTextParser`).
    func run(pastedText: String, fromShortcut: Bool = false, model: AppModel) async {
        let result = LinkTextParser.parse(pastedText, oneShowPerLine: fromShortcut)
        guard !result.isEmpty else {
            phase = .failed(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "The shortcut didn't get any shows from Apple Podcasts. You can import an export file from a Mac instead.")
                : String(localized: "There are no show links in what came through."))
            return
        }
        await run(result, model: model)
    }

    func run(_ result: ImportResult, model: AppModel) async {
        let pending = makePending(result)
        rows = pending.map { ShowRow(id: $0.id, title: $0.displayTitle, artworkURL: nil, state: .waiting) }
        playedCount = 0
        inProgressCount = 0
        queuedCount = 0
        phase = .addingShows

        let alreadyInLibrary = Set(model.podcasts.map(\.id))
        let podcastIDs = await addShows(pending, model: model)
        phase = .importingHistory
        let withHistory = await importHistory(result.history, podcastIDs: podcastIDs, model: model)
        await markBackCatalogPlayed(
            HistoryPlan.backCatalogShows(added: Set(podcastIDs.values), alreadyInLibrary: alreadyInLibrary, withHistory: withHistory),
            model: model
        )
        phase = .finished
        Self.logger.info("Import: \(self.addedCount) added, \(self.notFoundCount) not found")
        Self.logger.info("Import: \(self.playedCount) played, \(self.queuedCount) queued")
    }

    // MARK: - Shows

    private struct PendingShow: Sendable {
        let id: Int
        let source: PendingShowSource

        var displayTitle: String {
            switch source {
            case .link(let feed):
                feed.title ?? Self.slugTitle(feed.feedURL) ?? feed.feedURL.host ?? feed.feedURL.absoluteString
            case .name(let name): name.title
            }
        }

        /// "The Daily" from `podcasts.apple.com/us/podcast/the-daily/id1200361736`, until the
        /// directory answers with the real title.
        static func slugTitle(_ url: URL) -> String? {
            guard case .apple = ShowLink(url), url.pathComponents.count >= 2 else { return nil }
            let slug = url.pathComponents[url.pathComponents.count - 2]
            guard slug != "podcast" else { return nil }
            return slug.replacingOccurrences(of: "-", with: " ").capitalized
        }

        /// Keys history entries use to find this show: its feed URL or its name.
        var keys: [String] {
            switch source {
            case .link(let feed):
                [FeedURLNormalizer.key(for: feed.feedURL)] + (feed.title.map { [TitleNormalizer.key($0)] } ?? [])
            case .name(let name): [TitleNormalizer.key(name.title)]
            }
        }
    }

    private func makePending(_ result: ImportResult) -> [PendingShow] {
        let links = result.feeds.map(PendingShowSource.link)
        let names = result.showNames.map(PendingShowSource.name)
        return (links + names).enumerated().map { PendingShow(id: $0.offset, source: $0.element) }
    }

    /// Subscribes to every pending show, a few at a time, and returns which podcast each history
    /// key now points at.
    private func addShows(_ pending: [PendingShow], model: AppModel) async -> [String: UUID] {
        var podcastIDs: [String: UUID] = [:]
        let appleFeeds = await lookUpAppleIDs(in: pending)

        await withTaskGroup(of: (PendingShow, JimmyKit.Podcast?).self) { group in
            var nextIndex = 0
            var running = 0
            while nextIndex < pending.count || running > 0 {
                while nextIndex < pending.count, running < Self.concurrentShows {
                    let show = pending[nextIndex]
                    nextIndex += 1
                    running += 1
                    setState(.adding, for: show.id)
                    group.addTask { await self.subscribe(show, appleFeeds: appleFeeds, model: model) }
                }
                guard let (show, podcast) = await group.next() else { break }
                running -= 1
                if let podcast, let index = rows.firstIndex(where: { $0.id == show.id }) {
                    rows[index].title = podcast.title
                    rows[index].artworkURL = podcast.artworkURL
                    rows[index].state = .added
                    let podcastKeys = [TitleNormalizer.key(podcast.title), FeedURLNormalizer.key(for: podcast.feedURL)]
                    for key in show.keys + podcastKeys {
                        podcastIDs[key] = podcast.id
                    }
                } else {
                    setState(.notFound, for: show.id)
                }
            }
        }
        return podcastIDs
    }

    private func setState(_ state: ImportShowState, for id: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].state = state
    }

    /// Every Apple Podcasts id in the import resolved to its feed up front, in a few batched
    /// lookups rather than one request per show (Apple throttles bursts of single lookups).
    private func lookUpAppleIDs(in pending: [PendingShow]) async -> [Int: URL] {
        let ids = pending.compactMap { show -> Int? in
            guard case .link(let feed) = show.source, case .apple(let id) = ShowLink(feed.feedURL) else { return nil }
            return id
        }
        let results = (try? await directory.lookup(ids: ids)) ?? []
        return Dictionary(results.map { ($0.id, $0.feedURL) }, uniquingKeysWith: { first, _ in first })
    }

    private func subscribe(
        _ show: PendingShow,
        appleFeeds: [Int: URL],
        model: AppModel
    ) async -> (PendingShow, JimmyKit.Podcast?) {
        guard let feedURL = await resolveFeedURL(show, appleFeeds: appleFeeds) else { return (show, nil) }
        do {
            return (show, try await model.subscribe(feedURL: feedURL))
        } catch {
            Self.logger.error("Couldn't add \(feedURL.absoluteString): \(error.localizedDescription)")
            return (show, nil)
        }
    }

    /// The RSS feed behind a pending show: the link itself, an Apple Podcasts id from the batched
    /// lookup, or a name (from Spotify, or the shortcut's fallback) searched for.
    private func resolveFeedURL(_ show: PendingShow, appleFeeds: [Int: URL]) async -> URL? {
        switch show.source {
        case .name(let name):
            return await search(name)
        case .link(let feed):
            switch ShowLink(feed.feedURL) {
            case .feed(let url):
                return url
            case .apple(let id):
                if let url = appleFeeds[id] { return url }
                return await feed.title.asyncFlatMap { await self.search(ImportedShowName(title: $0, publisher: nil)) }
            case .spotify(let url):
                guard let title = await Self.spotifyShowTitle(url) ?? feed.title else { return nil }
                return await search(ImportedShowName(title: title, publisher: nil))
            }
        }
    }

    /// The show's feed from a directory search by name, then by the name without a tier or
    /// publisher suffix (see `DirectoryMatcher.fallback(for:)`).
    private func search(_ name: ImportedShowName) async -> URL? {
        if let url = await search(name, publisherRequired: false) { return url }
        guard let fallback = DirectoryMatcher.fallback(for: name) else { return nil }
        return await search(fallback.name, publisherRequired: fallback.publisherRequired)
    }

    private func search(_ name: ImportedShowName, publisherRequired: Bool) async -> URL? {
        let results = (try? await directory.search(query: name.title)) ?? []
        return DirectoryMatcher.bestMatch(for: name, in: results, publisherRequired: publisherRequired)?.feedURL
    }

    /// A Spotify show link's title, from Spotify's public oEmbed endpoint (no sign-in).
    private static func spotifyShowTitle(_ url: URL) async -> String? {
        var components = URLComponents(string: "https://open.spotify.com/oembed")
        components?.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        guard let endpoint = components?.url,
              let (data, _) = try? await URLSession.shared.data(from: endpoint) else { return nil }
        struct OEmbed: Decodable { let title: String }
        return try? JSONDecoder().decode(OEmbed.self, from: data).title
    }

    // MARK: - History

    /// Imported shows that came with no history get their back catalog marked played, so the
    /// Library is not a wall of unplayed episodes. Episodes from the last 7 days stay new.
    private func markBackCatalogPlayed(_ podcastIDs: Set<UUID>, model: AppModel) async {
        guard let store = model.readyStore else { return }
        for podcastID in podcastIDs {
            let episodes = (try? await store.episodes(podcastID: podcastID)) ?? []
            let existing = await Self.progress(of: episodes, in: store)
            let plan = HistoryPlan.backCatalog(episodes: episodes, existing: existing)
            for case .markPlayed(let id) in plan.actions { try? await store.markPlayed(id) }
        }
    }

    /// - Returns: the shows that had history entries, so the caller can treat the rest as history-less.
    @discardableResult
    private func importHistory(_ history: [ImportedEpisodeState], podcastIDs: [String: UUID], model: AppModel) async -> Set<UUID> {
        guard let store = model.readyStore, !history.isEmpty else { return [] }

        let podcastIDs = Self.withLibrary(podcastIDs, podcasts: model.podcasts)

        var statesByPodcast: [UUID: [ImportedEpisodeState]] = [:]
        for state in history {
            let key = state.feedURL.map { FeedURLNormalizer.key(for: $0) }
                ?? state.podcastTitle.map(TitleNormalizer.key)
            guard let key, let podcastID = podcastIDs[key] else { continue }
            statesByPodcast[podcastID, default: []].append(state)
        }

        var queue: [QueueCandidate] = []
        for (podcastID, states) in statesByPodcast {
            let episodes = (try? await store.episodes(podcastID: podcastID)) ?? []
            let existing = await Self.progress(of: episodes, in: store)
            let plan = HistoryPlan.make(states: states, episodes: episodes, existing: existing)
            for action in plan.actions {
                switch action {
                case .markPlayed(let id): try? await store.markPlayed(id)
                case .saveProgress(let progress): try? await store.saveProgress(progress)
                }
            }
            playedCount += plan.playedCount
            inProgressCount += plan.inProgressCount
            queue += plan.queue
        }

        let mostRecent = queue.sorted { $0.date > $1.date }.prefix(Self.queueLimit)
        for candidate in mostRecent where !model.isQueued(candidate.episodeID) {
            await model.enqueue(candidate.episodeID)
            queuedCount += 1
        }
        return Set(statesByPodcast.keys)
    }
}

/// Where one show in an import stands.
enum ImportShowState: Equatable { case waiting, adding, added, notFound }

/// A show as the import found it: a link (feed, Apple Podcasts or Spotify page) or only a name.
private enum PendingShowSource: Sendable {
    case link(ImportedFeed)
    case name(ImportedShowName)
}

extension LibraryImportSession {
    /// History for shows already in the library counts too, not only the ones just added.
    static func withLibrary(_ podcastIDs: [String: UUID], podcasts: [JimmyKit.Podcast]) -> [String: UUID] {
        var result = podcastIDs
        for podcast in podcasts {
            for key in [FeedURLNormalizer.key(for: podcast.feedURL), TitleNormalizer.key(podcast.title)]
            where result[key] == nil {
                result[key] = podcast.id
            }
        }
        return result
    }

    /// What Jimmy already knows, so an import never rolls back newer listening.
    static func progress(of episodes: [JimmyKit.Episode], in store: Store) async -> [UUID: JimmyKit.Progress] {
        var existing: [UUID: JimmyKit.Progress] = [:]
        for episode in episodes {
            if let progress = try? await store.progress(for: episode.id) { existing[episode.id] = progress }
        }
        return existing
    }
}

private extension Optional {
    func asyncFlatMap<U>(_ transform: (Wrapped) async -> U?) async -> U? {
        guard let self else { return nil }
        return await transform(self)
    }
}
