import Foundation
import JimmyKit
import Observation
import os
import UIKit

/// The one value Jimmy keeps in iCloud. `UbiquitousValue` in the app, an in-memory one in tests.
@MainActor
protocol CloudValue: AnyObject {
    var data: Data? { get set }
    /// Asks for what other devices wrote.
    func fetch()
    /// Calls `handler` when another device wrote, the iCloud account changed, or there is no room.
    func observe(_ handler: @escaping @MainActor (CloudEvent) -> Void)
}

enum CloudEvent {
    case changed, accountChanged, full
}

/// iCloud's key-value store. It belongs to the user's Apple Account and works offline: iOS sends what was written
/// when it can.
@MainActor
final class UbiquitousValue: CloudValue {
    static let key = "jimmy.library.v1"
    private let store = NSUbiquitousKeyValueStore.default
    private var observer: NSObjectProtocol?

    var data: Data? {
        get { store.data(forKey: Self.key) }
        set {
            store.set(newValue, forKey: Self.key)
            store.synchronize()
        }
    }

    func fetch() { store.synchronize() }

    func observe(_ handler: @escaping @MainActor (CloudEvent) -> Void) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { notification in
            let event: CloudEvent = switch notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int {
            case NSUbiquitousKeyValueStoreAccountChange: .accountChanged
            case NSUbiquitousKeyValueStoreQuotaViolationChange: .full
            default: .changed
            }
            MainActor.assumeIsolated { handler(event) }
        }
    }
}

/// Keeps the library the same on all of the user's devices while iCloud Sync is on. `Store.sync` decides what
/// changes; this runs it at the right times, and follows and unfollows what other devices did.
@Observable
@MainActor
final class CloudSync {
    static let defaultsKey = "iCloudSyncEnabled"

    enum Problem {
        /// Another device has a later version of Jimmy, which keeps more in iCloud.
        case needsUpdate
        case full
    }

    private(set) var problem: Problem?
    private(set) var isOn = false

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private let cloud: CloudValue
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var delayed: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var runsAgain = false
    @ObservationIgnored private var hasNewEpisodes = true
    /// Once a minute while playing, and when the app leaves the screen.
    @ObservationIgnored private var savesPlayingPlace = false
    @ObservationIgnored private var fetching: Task<Void, Never>?
    /// When each feed that couldn't be read may be tried again.
    @ObservationIgnored private var retryTimes: [URL: Date] = [:]
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "CloudSync")

    init(model: AppModel, cloud: CloudValue) {
        self.model = model
        self.cloud = cloud
    }

    // MARK: - When to sync

    func start() {
        guard !isOn, let store = model.readyStore else { return }
        isOn = true
        cloud.observe { [weak self] event in self?.handle(event) }
        cloud.fetch()
        observation = Task { [weak self] in
            do {
                for try await _ in store.observeSyncedLibrary() {
                    guard !Task.isCancelled else { return }
                    self?.syncSoon()
                }
            } catch {
                // The store closed. The other triggers go on.
            }
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self else { return }
                guard self.model.playback?.isPlaying == true else { continue }
                self.savesPlayingPlace = true
                await self.sync()
            }
        }
    }

    /// What iCloud and the database hold stays, so turning it on again continues where it was.
    func stop() {
        isOn = false
        problem = nil
        for task in [observation, timer, delayed, fetching] { task?.cancel() }
        (observation, timer, delayed, fetching) = (nil, nil, nil, nil)
        retryTimes = [:]
    }

    /// Turns sync off for a library that is about to be emptied, so that other devices keep theirs.
    func forget() async {
        let last = [running, fetching].compactMap { $0 }
        stop()
        for task in last { await task.value }
        try? await model.readyStore?.forgetSync()
    }

    /// Several changes in a row become one sync.
    func syncSoon() {
        guard isOn, delayed == nil else { return }
        delayed = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            self?.delayed = nil
            await self?.sync()
        }
    }

    func appBecameActive() {
        guard isOn else { return }
        cloud.fetch()
        syncSoon()
    }

    /// Episodes that other devices queued or started may have arrived.
    func feedsWereRefreshed() async {
        guard isOn else { return }
        hasNewEpisodes = true
        await sync()
    }

    /// The last chance before iOS suspends the app.
    func appWillSuspend() async {
        guard isOn else { return }
        let application = UIApplication.shared
        var background = UIBackgroundTaskIdentifier.invalid
        func end() {
            application.endBackgroundTask(background)
            background = .invalid
        }
        background = application.beginBackgroundTask(withName: "iCloud Sync") { end() }
        savesPlayingPlace = true
        await sync()
        end()
    }

    private func handle(_ event: CloudEvent) {
        guard isOn else { return }
        switch event {
        case .changed:
            syncSoon()
        case .full:
            problem = .full
        case .accountChanged:
            Task {
                // Another person's library, or none. Neither says that anything here was unfollowed.
                await running?.value
                try? await model.readyStore?.forgetSync()
                hasNewEpisodes = true
                await sync()
            }
        }
    }

    // MARK: - Syncing

    /// Returns once a sync that started after this call has finished.
    func sync() async {
        guard isOn else { return }
        if let running {
            runsAgain = true
            return await running.value
        }
        let task = Task {
            repeat {
                runsAgain = false
                await syncOnce()
            } while runsAgain && isOn
            running = nil
        }
        running = task
        await task.value
    }

    private func syncOnce() async {
        guard let store = model.readyStore, let playback = model.playback else { return }
        // So the snapshot has the place the listener is at now.
        let savesPlace = savesPlayingPlace
        savesPlayingPlace = false
        if savesPlace, playback.isPlaying, !playback.isStandalone { await playback.flush() }

        let looksForEpisodes = hasNewEpisodes
        hasNewEpisodes = false
        let result: SyncResult
        do {
            let loaded = playback.isStandalone ? nil : playback.currentEpisode?.id
            result = try await store.sync(with: cloud.data, loadedEpisodeID: loaded, isPlaying: playback.isPlaying,
                                          savesPlayingPlace: savesPlace, hasNewEpisodes: looksForEpisodes)
        } catch {
            hasNewEpisodes = hasNewEpisodes || looksForEpisodes
            switch error {
            case SyncDocument.DataError.newerVersion: problem = .needsUpdate
            case SyncDocument.DataError.tooLarge: problem = .full
            default: break
            }
            Self.logger.error("Sync failed: \(error.localizedDescription, privacy: .private)")
            return
        }
        // Turned off meanwhile: this device's part must not be written any more.
        guard isOn else { return }
        if let progress = result.loadedEpisodeProgress { await follow(progress, in: playback) }
        if let upload = result.upload {
            problem = nil
            cloud.data = upload
        } else if problem == .needsUpdate {
            problem = nil
        }
        if result.changedQueue { NotificationCenter.default.post(name: .queueOrderChanged, object: nil) }
        for id in result.showsToUnfollow { await unfollow(id, in: playback) }
        fetch(result)
    }

    private func follow(_ progress: JimmyKit.Progress, in playback: Playback) async {
        guard !playback.isPlaying, !playback.isStandalone, playback.currentEpisode?.id == progress.episodeID else { return }
        playback.adoptSyncedProgress(progress)
        guard progress.isFinished else { return }
        // Played to the end elsewhere, so it isn't what to go on with here.
        await playback.stop()
        clearRestoredEpisode(progress.episodeID)
    }

    private func unfollow(_ podcastID: UUID, in playback: Playback) async {
        if !playback.isStandalone, let episode = playback.currentEpisode, episode.podcastID == podcastID {
            // Not under the listener. A later sync does it.
            guard !playback.isPlaying else { return }
            await playback.stop()
            clearRestoredEpisode(episode.id)
        }
        await model.unsubscribe(podcastID)
    }

    private func clearRestoredEpisode(_ id: UUID) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: PrivateHPRPreview.lastEpisodeKey) == id.uuidString {
            defaults.removeObject(forKey: PrivateHPRPreview.lastEpisodeKey)
        }
    }

    // MARK: - Shows from other devices

    private func fetch(_ result: SyncResult) {
        guard fetching == nil else { return }
        let now = Date()
        func isDue(_ url: URL) -> Bool { retryTimes[url].map { $0 <= now } ?? true }
        let follows = result.showsToFollow.filter(isDue)
        let previews = result.feedsWithQueuedEpisodes.filter(isDue)
        guard !follows.isEmpty || !previews.isEmpty else { return }
        for url in follows + previews { retryTimes[url] = now.addingTimeInterval(4 * 60) }

        fetching = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                var waiting = (follows.map { ($0, true) } + previews.map { ($0, false) })[...]
                func startNext() {
                    guard !Task.isCancelled, let (url, isFollow) = waiting.popFirst() else { return }
                    group.addTask { [weak self] in await self?.fetch(url, isFollow: isFollow) }
                }
                for _ in 0..<4 { startNext() }
                while await group.next() != nil { startNext() }
            }
            guard !Task.isCancelled, let self else { return }
            self.fetching = nil
            await self.feedsWereRefreshed()
        }
    }

    private func fetch(_ url: URL, isFollow: Bool) async {
        do {
            if isFollow {
                // Another device can unfollow it while it waits here or is being read.
                guard let store = model.readyStore, try await !store.isUnfollowedElsewhere(url) else { return }
                let podcast = try await model.subscribe(feedURL: url)
                if try await store.isUnfollowedElsewhere(url) { await model.unsubscribe(podcast.id) }
            } else if let store = model.readyStore {
                let (podcast, episodes) = try await model.previewPodcast(feedURL: url)
                let guids = model.previewGUIDs[podcast.id] ?? [:]
                for episode in try await store.missingQueuedEpisodes(in: episodes, of: url, guids: guids) {
                    _ = try await store.appendPreviewEpisode(episode, from: podcast, guid: guids[episode.id])
                }
            }
        } catch {
            Self.logger.error("Could not read a synced show: \(error.localizedDescription, privacy: .private)")
        }
    }
}
