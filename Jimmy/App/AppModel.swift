import Foundation
import MediaPlayer
import Observation
import JimmyKit

/// Owns the one JimmyKit `Store` every screen reads and writes through, the `Playback` object
/// built on top of it — the one player now, driving the audio session, remote commands and Now
/// Playing through `Ready`'s controllers — and `Downloads` (see `AppModel+Downloads.swift`),
/// using the same background `URLSession` identifier `DownloadManager` used to
/// (`com.chenkahana.Jimmy.downloads`), now that `DownloadManager` itself is gone.
@Observable
@MainActor
final class AppModel: Sendable {
    /// Whether opening the store succeeded. There's no "still opening" case: `Store.init` is
    /// synchronous, so this is known by the time anything can observe `launchState`.
    enum LaunchState {
        case ready(Ready)
        case failed(Failure)
    }

    struct Ready {
        let store: Store
        let playback: Playback
        let audioSession: AudioSessionController
        let remoteCommands: RemoteCommandController
        let nowPlaying: NowPlayingController
        let downloads: Downloads
    }

    struct Failure {
        /// Description of the error `Store.init` threw, shown as-is on the launch failure screen.
        let message: String
    }

    private(set) var launchState: LaunchState

    /// The queue's episodes, in play order — kept current by `store.observeQueue()`. Empty
    /// (rather than stale) whenever `launchState` isn't `.ready`.
    private(set) var queue: [JimmyKit.Episode] = []
    private var queueObservationTask: Task<Void, Never>?

    /// The subscribed podcasts, kept current by `store.observePodcasts()` — see
    /// `AppModel+Library.swift`. Empty (rather than stale) whenever `launchState` isn't `.ready`.
    private(set) var podcasts: [JimmyKit.Podcast] = []
    /// `FeedURLNormalizer` keys of every address the subscribed podcasts have or had, so a directory that still
    /// lists a show's old address finds it followed.
    private(set) var followedFeedKeys: Set<String> = []
    /// Publisher IDs of the previewed episodes by podcast and episode, for `appendPreviewEpisode`.
    @ObservationIgnored var previewGUIDs: [UUID: [UUID: String]] = [:]
    /// False until `podcasts` holds the store's first snapshot, so an empty library can be told apart from
    /// one that hasn't loaded yet.
    private(set) var hasLoadedPodcasts = false
    private var podcastsObservationTask: Task<Void, Never>?

    /// The most recent `refreshAll()`/`refresh(_:)` failures, keyed by podcast id, for the
    /// Library screen to show. A podcast absent from this dictionary either refreshed
    /// successfully last time or hasn't been refreshed yet this launch. Written from
    /// `AppModel+Library.swift`, so this can't be `private(set)` (that's file-scoped, not
    /// type-scoped) — every other `AppModel+*.swift` extension can set it too, by convention only.
    var lastRefreshErrors: [UUID: String] = [:]
    @ObservationIgnored let openEpisodePages = NSHashTable<EpisodeDetailViewModel>.weakObjects()

    @ObservationIgnored let feedPriorityHintUpdater = FeedPriorityHintUpdater()

    private let databasePath: String
    private let legacyInput: () -> LegacyInput?

    // MARK: - Playback side-effect bookkeeping (see AppModel+Playback.swift)

    /// Avoids restarting listening-time tracking (see `AppModel+ListeningStats.swift`) on every
    /// unrelated playback state change (duration/rate ticks) — only when `isPlaying` itself
    /// actually flips.
    var lastObservedIsPlaying = false
    /// Avoids rewriting `lastPlayingEpisodeID` on every tick — only when the episode changes.
    var lastObservedEpisodeID: UUID?
    /// Follows the stored address of the episode in the player, which a refresh can change.
    @ObservationIgnored var storedAudioTask: Task<Void, Never>?
    /// The loaded episode that `storedAudioTask` was started for.
    @ObservationIgnored var storedAudioEpisode: (id: UUID, audioURL: URL?)?
    /// Now Playing artwork, fetched once per episode id and reused across position/rate updates.
    var nowPlayingArtworkCache: [UUID: MPMediaItemArtwork] = [:]
    /// Up to `WatchSessionState.maxRecentCount` distinct episodes that started playing this
    /// session, most-recent-first — mirrored to the watch as "Recent" (see
    /// `AppModel+WatchSession.swift`). Not persisted: starts empty each launch.
    var recentlyPlayedEpisodes: [JimmyKit.Episode] = []
    /// When the episode currently playing started this listening session, for
    /// `AppModel+ListeningStats.swift` to log elapsed seconds once it pauses/stops — replacing a
    /// 5-second polling `Timer` the old listening-stats service used for the same purpose.
    var listeningSessionStartedAt: Date?
    var listeningSessionPodcastID: UUID?
    var activeAnalysisIDs: Set<UUID> = []
    @ObservationIgnored var pendingPrivateHPRPlay: UUID?
    /// Counts `play` calls, so only the latest of two quick Play taps loads and goes to the front.
    var playRequestCount = 0
    /// The last Queue write Play or Next started; the next one waits for it, so they land in order.
    var playQueueWrite: Task<Void, Never>?

    /// Old singletons that can't read the environment (episode rows, ...) reach the queue and
    /// `playback` through this until they're deleted in later PRs. `WatchConnectivityService` and `CarPlayManager` reach it the
    /// same way, permanently — both are session/scene delegates with no SwiftUI environment of
    /// their own to read from. Set once, in `JimmyApp.init()`.
    static weak var current: AppModel?

    /// Fetches feeds for `subscribe(feedURL:)`/`refreshAll()`/`refresh(_:)` — see
    /// `AppModel+Library.swift`. Injectable so tests can pass one built on a stubbed
    /// `URLSession` instead of hitting the network.
    let feedFetcher: FeedFetcher
    @ObservationIgnored let shareLinkResolver: ShareLinkResolver
    @ObservationIgnored let feedRefreshGate = FeedRefreshGate()
    /// Does nothing until it is started.
    @ObservationIgnored private(set) lazy var cloudSync = CloudSync(model: self, cloud: cloudValue())
    private let cloudValue: () -> CloudValue

    init(
        databasePath: String,
        legacyInput: @escaping () -> LegacyInput? = { nil },
        feedFetcher: FeedFetcher = FeedFetcher(),
        shareLinkResolver: ShareLinkResolver = ShareLinkResolver(),
        cloudValue: @escaping @autoclosure () -> CloudValue = UbiquitousValue()
    ) {
        self.cloudValue = cloudValue
        self.databasePath = databasePath
        self.legacyInput = legacyInput
        self.feedFetcher = feedFetcher
        self.shareLinkResolver = shareLinkResolver
        self.launchState = Self.open(databasePath: databasePath, legacyInput: legacyInput())
        startObservingQueueIfReady()
        startObservingPodcastsIfReady()
        startObservingPlaybackIfReady()
    }

    /// Tries opening the store again at the same path, e.g. after the user tapped "Try Again".
    func retry() {
        launchState = Self.open(databasePath: databasePath, legacyInput: legacyInput())
        startObservingQueueIfReady()
        startObservingPodcastsIfReady()
        startObservingPlaybackIfReady()
    }

    private func startObservingQueueIfReady() {
        queueObservationTask?.cancel()
        queueObservationTask = nil
        queue = []

        guard case .ready(let ready) = launchState else { return }
        let store = ready.store
        queueObservationTask = Task { [weak self] in
            do {
                for try await episodes in store.observeQueue() {
                    guard let self, !Task.isCancelled else { return }
                    self.queue = episodes
                    self.pushWatchState()
                }
            } catch {
                // The observation stopped (e.g. the store closed); the queue just stops updating.
            }
        }
    }

    private func startObservingPodcastsIfReady() {
        podcastsObservationTask?.cancel()
        podcastsObservationTask = nil
        podcasts = []
        followedFeedKeys = []
        hasLoadedPodcasts = false

        guard case .ready(let ready) = launchState else { return }
        let store = ready.store
        podcastsObservationTask = Task { [weak self] in
            do {
                for try await podcasts in store.observePodcasts() {
                    // A move changes the podcast too, so former addresses need no observation of their own.
                    let keys = (try? await store.followedFeedKeys()) ?? Set(podcasts.map { FeedURLNormalizer.key(for: $0.feedURL) })
                    guard let self, !Task.isCancelled else { return }
                    self.podcasts = podcasts
                    self.followedFeedKeys = keys
                    self.hasLoadedPodcasts = true
                }
            } catch {
                // The observation stopped (e.g. the store closed); podcasts just stop updating.
            }
        }
    }

    /// Moves `jimmy.db` and its `-wal`/`-shm` files aside (to `<name>.broken-<timestamp>`, in the
    /// same folder — never deleted, so the library can still be recovered later) and tries
    /// opening a fresh store at the same path.
    func resetLibrary() {
        let timestamp = Int(Date().timeIntervalSince1970)
        let fileManager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let source = databasePath + suffix
            guard fileManager.fileExists(atPath: source) else { continue }
            try? fileManager.moveItem(atPath: source, toPath: source + ".broken-\(timestamp)")
        }
        retry()
    }

    private static func open(databasePath: String, legacyInput: LegacyInput?) -> LaunchState {
        do {
            let store = try Store(path: databasePath, legacy: legacyInput)
            let downloads = makeDownloads(store: store, databasePath: databasePath)
            let engine = AVPlayerEngine()
            engine.volumeBoost = VolumeBoost.stored()
            engine.voiceClarity = UserDefaults.standard.bool(forKey: Playback.voiceClarityDefaultsKey)
            let playback = Playback(
                engine: engine,
                progressStore: StorePlaybackSource(store: store),
                // Posts `.episodeRemovedFromQueue` on auto-advance too, not just a user-initiated
                // `AppModel.dequeue` — see `NotifyingQueueSource`.
                queueSource: NotifyingQueueSource(store: store)
            )
            playback.setSkipSilence(UserDefaults.standard.bool(forKey: Playback.skipSilenceDefaultsKey))
            playback.audioAnalysisProvider = { episodeID in
                try? await store.audioAnalysis(for: episodeID)
            }
            playback.saveLearnedLoudness = { episodeID, lufs in
                try? await store.saveLearnedLoudness(lufs, for: episodeID)
            }
            // A downloaded episode plays from disk no matter how playback reaches it — a direct
            // `AppModel.play`, auto-advance, or the remote "next track" command.
            playback.resolveAudioURL = { episode in
                // A locally imported episode's `audioURL` has no scheme — it's a path relative to
                // the app container (see `LocalAudioImporter`), not a remote URL to download.
                if let audioURL = episode.audioURL, audioURL.scheme == nil {
                    let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                    return documentsDirectory?.appendingPathComponent(audioURL.path)
                }
                return downloads.fileURL(for: episode.id) ?? episode.audioURL.map(SecureURL.upgraded)
            }
            playback.beginNaturalQueueHandoff = { QueueHandoffBackgroundTime.begin() }
            let audioSession = AudioSessionController(playback: playback)
            return .ready(Ready(
                store: store,
                playback: playback,
                audioSession: audioSession,
                remoteCommands: RemoteCommandController(playback: playback),
                nowPlaying: NowPlayingController(),
                downloads: downloads
            ))
        } catch {
            return .failed(Failure(message: String(describing: error)))
        }
    }
}

// MARK: - Playback

extension AppModel {
    /// The one `Playback`, or `nil` while `launchState` isn't `.ready`. Old singletons that can't
    /// read the environment reach it through `AppModel.current?.playback`.
    var playback: Playback? {
        guard case .ready(let ready) = launchState else { return nil }
        return ready.playback
    }
}

// MARK: - Database path and legacy input

extension AppModel {
    /// `Documents/jimmy.db`, the same file every earlier build used.
    static func defaultDatabasePath() -> String {
        let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documentsDirectory.appendingPathComponent("jimmy.db").path
    }

    /// A fresh, private path for unit tests, never the user's real database.
    static func temporaryDatabasePath() -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppModel-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("jimmy.db").path
    }

    /// Chooses the on-disk database path for this launch: `DemoLibrary`'s throwaway temp path
    /// when `-demoLibrary` is passed (see `DemoLibrary.seed(into:)`, called separately once the
    /// store opens), a temp path for unit tests, and the user's real `Documents/jimmy.db`
    /// otherwise — in that priority order, so a demo-library test launch never touches the real
    /// database even if `XCTestConfigurationFilePath` also happens to be set.
    static func launchDatabasePath(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        isRunningUnitTests: Bool
    ) -> String {
        if DemoLibrary.isRequested(arguments: arguments) {
            return DemoLibrary.makeDatabasePath()
        }
        if isRunningUnitTests {
            return temporaryDatabasePath()
        }
        return defaultDatabasePath()
    }

    /// Reads today's legacy sources from disk, for `Store`'s one-time `v20_legacy_import`
    /// migration. Keys and paths match what the old app writes today:
    /// `AudioPlayerService.lastPlayingEpisodeID`, `GRDBRepositories`/`PodcastRepository`'s
    /// `"saved_podcasts"`, the old queue's `"episode_queue"`, `FileStorage`'s
    /// `Documents/AppData/podcasts.json`, and the pre-`Store` listening-stats service's
    /// `Documents/listening_stats.json`.
    static func legacyInputFromDisk() -> LegacyInput {
        let defaults = UserDefaults.standard
        let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first

        var lastPlayedEpisodeID: UUID?
        if let episodeIDString = defaults.string(forKey: "lastPlayingEpisodeID") {
            lastPlayedEpisodeID = UUID(uuidString: episodeIDString)
        }

        return LegacyInput(
            savedPodcastsData: defaults.data(forKey: "saved_podcasts"),
            appDataPodcastsData: documentsDirectory
                .flatMap { try? Data(contentsOf: $0.appendingPathComponent("AppData/podcasts.json")) },
            episodeQueueData: defaults.data(forKey: "episode_queue"),
            listeningStatsData: documentsDirectory
                .flatMap { try? Data(contentsOf: $0.appendingPathComponent("listening_stats.json")) },
            lastPlayedEpisodeID: lastPlayedEpisodeID
        )
    }
}

// MARK: - Queue

extension AppModel {
    /// The one `Store`, or `nil` while `launchState` isn't `.ready`. Shared by every
    /// `AppModel+*.swift` extension in this module (queue, library, ...).
    var readyStore: Store? {
        guard case .ready(let ready) = launchState else { return nil }
        return ready.store
    }

    /// The queue's episode ids, in play order.
    var queueEpisodeIDs: [UUID] { queue.map(\.id) }

    /// Whether `episodeID` is currently queued.
    func isQueued(_ episodeID: UUID) -> Bool {
        queue.contains { $0.id == episodeID }
    }

    /// Inserts (or moves, if already queued) `episodeID` to `position` (1 = first). Omitting
    /// `position` appends to the end of the queue.
    ///
    /// Posts the same `.episodeAddedToQueue`/`.queueOrderChanged` notifications the old
    /// `GRDBPlaybackStateRepository` used to, so old `ObservableObject` view models that can't
    /// use `@Observable` tracking (unlike a SwiftUI view body reading `AppModel` directly) stay
    /// live without each one re-implementing its own polling.
    func enqueue(_ episodeID: UUID, at position: Int? = nil) async {
        guard let readyStore else { return }
        // Read the live queue rather than trusting `self.queue`: it's only refreshed
        // asynchronously by `observeQueue()`, so it can still be stale immediately after a
        // preceding enqueue/dequeue call on the same episode-adding sequence.
        let currentQueue = (try? await readyStore.queue()) ?? []
        let wasQueued = currentQueue.contains { $0.id == episodeID }
        try? await readyStore.enqueue(episodeID, at: position ?? currentQueue.count + 1)
        NotificationCenter.default.post(name: wasQueued ? .queueOrderChanged : .episodeAddedToQueue, object: episodeID)
    }

    /// The stored owner's cover for `episodeID`, followed or Queue-only; nil for an episode not saved.
    func ownerArtworkURL(for episodeID: UUID) async -> URL? {
        guard let readyStore else { return nil }
        return try? await readyStore.ownerArtworkURL(episodeID: episodeID)
    }

    /// "Play Next": inserts (or moves) `episodeID` right after the episode in the player, wherever that sits in the
    /// queue, since Next goes on from it. When the player holds nothing from the queue, the episode goes first.
    func playNext(_ episodeID: UUID) async {
        guard let readyStore else { return }
        // Without the queue there's no telling where "next" is; better to do nothing than to guess the front.
        guard let queue = try? await readyStore.queue() else { return }
        // The episode in the player, already queued, stays put: moving it would change what follows it.
        if episodeID == playback?.currentEpisode?.id, queue.contains(where: { $0.id == episodeID }) { return }
        // Positions as they will be once `episodeID` itself has left its old place.
        let others = queue.filter { $0.id != episodeID }
        let loaded = others.firstIndex { $0.id == playback?.currentEpisode?.id }
        await enqueue(episodeID, at: loaded.map { $0 + 2 } ?? 1)
    }

    /// Moves an already-queued `episodeID` to the front of the queue. A no-op if it isn't queued.
    func moveToTop(_ episodeID: UUID) async {
        await moveInQueue(episodeID, to: 1)
    }

    /// Moves an already-queued `episodeID` to the end of the queue. A no-op if it isn't queued.
    func moveToBottom(_ episodeID: UUID) async {
        guard let readyStore else { return }
        let currentQueue = (try? await readyStore.queue()) ?? []
        await moveInQueue(episodeID, to: currentQueue.count)
    }

    /// Moves an already-queued `episodeID` to `position` (1 = first).
    func moveInQueue(_ episodeID: UUID, to position: Int) async {
        guard let readyStore else { return }
        try? await readyStore.moveInQueue(episodeID, to: position)
        NotificationCenter.default.post(name: .queueOrderChanged, object: episodeID)
    }

    /// Moves an already-queued `episodeID` to just after the nearest of `rowsAbove` still queued.
    func moveInQueue(_ episodeID: UUID, after rowsAbove: [UUID]) async {
        guard let readyStore else { return }
        try? await readyStore.moveInQueue(episodeID, after: rowsAbove)
        NotificationCenter.default.post(name: .queueOrderChanged, object: episodeID)
    }

    /// Removes `episodeID` from the queue, if present.
    func dequeue(_ episodeID: UUID) async {
        await dequeue([episodeID])
    }

    /// Removes all of `episodeIDs` from the queue at once.
    func dequeue(_ episodeIDs: [UUID]) async {
        guard let readyStore else { return }
        try? await readyStore.dequeue(episodeIDs)
        for episodeID in episodeIDs {
            NotificationCenter.default.post(name: .episodeRemovedFromQueue, object: episodeID)
        }
    }

    /// Undoes a removal: puts `episodeIDs` back where they were in `order`, the whole queue before it.
    func restoreToQueue(_ episodeIDs: [UUID], order: [UUID]) async {
        guard let readyStore else { return }
        let restored = (try? await readyStore.restoreToQueue(Set(episodeIDs), order: order)) ?? []
        for episodeID in restored {
            NotificationCenter.default.post(name: .episodeAddedToQueue, object: episodeID)
        }
    }

    /// Removes every queued episode belonging to `podcastID` (e.g. on unsubscribe).
    func removeEpisodesFromPodcast(_ podcastID: UUID) async {
        guard let readyStore else { return }
        let currentQueue = (try? await readyStore.queue()) ?? []
        for episode in currentQueue where episode.podcastID == podcastID {
            try? await readyStore.dequeue(episode.id)
        }
    }

    /// Empties the queue.
    func clearQueue() async {
        guard let readyStore else { return }
        let currentQueue = (try? await readyStore.queue()) ?? []
        for episode in currentQueue {
            try? await readyStore.dequeue(episode.id)
        }
    }

    /// Moves every queued episode to a random position.
    func shuffleQueue() async {
        guard let readyStore else { return }
        var ids = ((try? await readyStore.queue()) ?? []).map(\.id)
        ids.shuffle()
        for (index, episodeID) in ids.enumerated() {
            try? await readyStore.moveInQueue(episodeID, to: index + 1)
        }
    }

    /// Resolves the queue's episode ids into the old app's richer `Episode` model (progress,
    /// played state, title, artwork — fields `JimmyKit.Episode` doesn't carry yet), for old
    /// singletons (e.g. `SharedDataStore`'s widget payload) that still render or export them.
    func resolveQueueEpisodes() async -> [Jimmy.Episode] {
        guard let readyStore else { return [] }
        var episodes: [Jimmy.Episode] = []
        for episodeID in queueEpisodeIDs {
            guard let episode = try? await readyStore.episode(id: episodeID) else { continue }
            let progress = try? await readyStore.progress(for: episodeID)
            let item = JimmyKit.EpisodeListItem(episode: episode, progress: progress, isQueued: true)
            episodes.append(item.asLegacyEpisode())
        }
        return episodes
    }
}
