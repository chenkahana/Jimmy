import Foundation
import JimmyKit
import MediaPlayer
import UIKit

/// Drives everything around `Playback` that used to live in `AudioPlayerService`: Now Playing
/// (title/show/artwork/elapsed/duration/rate), listening stats, the widget's and watch's copies of
/// what's playing, and `lastPlayingEpisodeID` for restore-on-launch. The audio session is
/// activated only when playback starts. The surrounding state is driven from one
/// `withObservationTracking` loop on `playback`'s observable state, since `Playback` is
/// `@Observable`, not an `ObservableObject` Combine can subscribe to.
extension AppModel {
    /// Loads `episode` into `Playback` (which resolves a downloaded local file over its remote URL
    /// itself — see `playback.resolveAudioURL`), and moves it to queue position 1 — the same
    /// "resume/play now always goes to the front of the queue" behavior `AudioPlayerService
    /// .loadEpisode` applied.
    ///
    /// Returns whether this call installed a media item for `episode` (`Playback.load`'s result).
    /// `false`, changing nothing, when a later Play or load overtook this one while it waited.
    @discardableResult
    func play(_ episode: JimmyKit.Episode, startPlaying: Bool = true, movesToFront: Bool = true) async -> Bool {
#if JIMMY_PRIVATE_HPR_PREVIEW
        pendingPrivateHPRPlay = nil
#endif
        guard let playback else { return false }
        playRequestCount += 1
        let request = playRequestCount
        await ensureEpisodeIsSaved(episode)
        guard request == playRequestCount else { return false }
        // A preview resume bumps `playRequestCount` without loading, so the request is checked
        // here too, not only by a newer load.
        let installed = await playback.load(
            episode: episode, startPlaying: startPlaying, canCommit: { request == self.playRequestCount }
        )
        // A load another caller overtook leaves a different episode current; one with no playable
        // URL still names this episode and goes to the front of the queue like any other.
        guard request == playRequestCount, playback.currentEpisode?.id == episode.id else { return false }
        if movesToFront {
            await writeQueue(for: request) { await $0.enqueue(episode.id, at: 1) }
            guard request == playRequestCount else { return false }
        }
        if let fileURL = downloads?.fileURL(for: episode.id) {
            analyzeInBackgroundIfNeeded(episodeID: episode.id, fileURL: fileURL)
        }
        return installed
    }

    /// Runs Play's and Next's Queue writes one at a time, in the order they were requested, and
    /// skips one whose Play a newer one overtook, so a slow write can't land after a newer one.
    private func writeQueue(for request: Int, _ write: @escaping (AppModel) async -> Void) async {
        let previous = playQueueWrite
        let task = Task { [weak self] in
            await previous?.value
            guard let self, request == self.playRequestCount else { return }
            await write(self)
        }
        playQueueWrite = task
        await task.value
    }

    func analyzeInBackgroundIfNeeded(episodeID: UUID, fileURL: URL) {
        guard let readyStore else { return }
        guard activeAnalysisIDs.insert(episodeID).inserted else { return }
        Task { [weak self] in
            defer { self?.activeAnalysisIDs.remove(episodeID) }
            let analysis = await Task.detached(priority: .utility) { () -> AudioAnalysis? in
                if let existing = try? await readyStore.audioAnalysis(for: episodeID),
                   !existing.isStreamEstimate {
                    return nil
                }
                guard let result = try? await AudioAnalyzer.analyze(fileURL: fileURL) else { return nil }
                let analysis = AudioAnalysis(
                    episodeID: episodeID,
                    integratedLUFS: result.integratedLUFS,
                    samplePeak: result.samplePeak,
                    silenceRanges: result.silenceRanges
                )
                try? await readyStore.saveAudioAnalysis(analysis)
                return analysis
            }.value
            if let analysis {
                self?.playback?.applyAudioAnalysis(analysis)
            }
        }
    }

    /// Upserts `episode` first when it isn't in the database yet — e.g. a Discover preview episode
    /// the user taps play on before ever subscribing — the way `AudioPlayerService.loadEpisode`
    /// did. Without this, the `progress`/`queue` tables' foreign keys against `episodes` silently
    /// fail (every write here goes through `try?`), so nothing — position, queue membership,
    /// restore-on-launch — persists for it. A no-op if `podcastID` isn't subscribed either (a true
    /// not-yet-subscribed preview episode): the same silent no-op this always was.
    ///
    /// Not `private`: `DemoLibrary.seed(into:)` calls this too, for every episode it queues.
    func ensureEpisodeIsSaved(_ episode: JimmyKit.Episode) async {
        guard let readyStore, let podcastID = episode.podcastID else { return }
        guard (try? await readyStore.episode(id: episode.id)) == nil else { return }
        guard let podcast = podcasts.first(where: { $0.id == podcastID }) else { return }
        try? await readyStore.addLocalEpisode(episode, to: podcast)
    }

    /// Restores whatever was last playing, paused, the way `AudioPlayerService` did at launch.
    /// Call once, after `SettingsViewModel` has written its `autoRestoreLastEpisode` default.
    func restoreLastEpisodeIfEnabled() async {
        let defaults = UserDefaults.standard
        switch PrivateHPRPreview.restoreTarget(in: defaults) {
        case .privatePreview:
            // Never fall back to ordinary Play for the preview marker. A missing cache, expired
            // review or disabled build leaves the player empty and preserves the existing Queue.
            if let card = PrivateHPRPreview.currentCard() {
                try? await openPrivateHPRPreview(card, startPlaying: false)
            }
        case .library(let episodeID):
            guard let readyStore, let episode = try? await readyStore.episode(id: episodeID) else { return }
            // Opening the app is no reason to change the Queue, which another device may have reordered since.
            await play(episode, startPlaying: false, movesToFront: false)
        case .none:
            return
        }
    }

    func openPrivateHPRPreview(_ card: DiscoverRecommendationAdapter.Card, startPlaying: Bool) async throws {
        // A Play whose card left the screen before this ran must not start audio.
        guard let playback, !Task.isCancelled, card == PrivateHPRPreview.currentCard() else { return }
        // The last Play wins: a library Play still waiting stands down for this one.
        playRequestCount += 1
        if playback.isStandalone, playback.currentEpisode?.id == PrivateHPRPreview.playbackID {
            if startPlaying {
                playback.play()
                UserDefaults.standard.set(PrivateHPRPreview.restoreMarker, forKey: PrivateHPRPreview.lastEpisodeKey)
            }
            return
        }

        let request = UUID()
        pendingPrivateHPRPlay = request
        defer { if pendingPrivateHPRPlay == request { pendingPrivateHPRPlay = nil } }
        let file = try await PrivateHPRPreview.verifiedLocalMedia(allowDownload: startPlaying)
        // A stale verification mustn't enter the loader: that alone overtakes a newer library load.
        guard pendingPrivateHPRPlay == request, !Task.isCancelled, PrivateHPRPreview.currentCard() == card else { return }
        let defaults = UserDefaults.standard
        let loaded = await playback.loadStandalone(
            episode: PrivateHPRPreview.episode(for: card), file: file,
            position: PrivateHPRPreview.savedPosition(in: defaults), startPlaying: startPlaying,
            canCommit: { self.pendingPrivateHPRPlay == request && !Task.isCancelled && PrivateHPRPreview.currentCard() == card },
            savePosition: { defaults.set($0, forKey: PrivateHPRPreview.positionKey) }
        )
        if loaded, playback.isStandalone, playback.currentEpisode?.id == PrivateHPRPreview.playbackID {
            defaults.set(PrivateHPRPreview.restoreMarker, forKey: PrivateHPRPreview.lastEpisodeKey)
        }
    }

    func closePrivateHPRPreview() async {
        pendingPrivateHPRPlay = nil
        if let playback, playback.isStandalone, playback.currentEpisode?.id == PrivateHPRPreview.playbackID {
            await playback.stop()
        }
        let defaults = UserDefaults.standard
        if defaults.string(forKey: PrivateHPRPreview.lastEpisodeKey) == PrivateHPRPreview.restoreMarker {
            defaults.removeObject(forKey: PrivateHPRPreview.lastEpisodeKey)
        }
        defaults.removeObject(forKey: PrivateHPRPreview.positionKey)
    }

    /// Updates both the in-memory skip intervals `Playback.skipForward()`/`skipBackward()` use and
    /// the lock-screen/Control-Center intervals, together — call when the user changes the
    /// Settings skip-duration pickers.
    func updateSkipIntervals(forward: TimeInterval, backward: TimeInterval) {
        guard case .ready(let ready) = launchState else { return }
        ready.playback.skipForwardInterval = forward
        ready.playback.skipBackwardInterval = backward
        ready.remoteCommands.updateSkipIntervals(forward: forward, backward: backward)
    }

    /// Flushes the current position immediately. Call when the app is about to enter the
    /// background (`JimmyApp`'s `scenePhase` handling) — `Playback`'s own saves are throttled.
    func flushPlaybackForBackground() {
        guard let playback else { return }
        Task {
            await playback.flush()
            await cloudSync.appWillSuspend()
        }

        // Also log the listening session so far, restarting it right away if still playing — a
        // kill while backgrounded shouldn't lose time played before the kill.
        if playback.isPlaying, !playback.isStandalone {
            flushListeningSession()
            startListeningSession(podcastID: playback.currentEpisode?.podcastID)
        }
    }

    func startObservingPlaybackIfReady() {
        guard case .ready(let ready) = launchState else { return }
        // Clears `lastPlayingEpisodeID` the moment an episode finishes — whether or not there was
        // a next one to advance to — instead of leaving it pointing at an already-finished episode
        // until something else happens to overwrite it (which is what let a finished last-in-queue
        // episode get re-enqueued by `restoreLastEpisodeIfEnabled` on the next launch).
        ready.downloads.onDownloadFinished = { [weak self] episodeID, fileURL in
            self?.analyzeInBackgroundIfNeeded(episodeID: episodeID, fileURL: fileURL)
        }
        ready.remoteCommands.nextTrack = { [weak self] in await self?.skipToNextInQueue() }
        ready.remoteCommands.changeRate = { rate in
            // Through Settings, so Now Playing, the saved speed and playback all agree.
            SettingsViewModel.shared.playbackSpeed = Double(rate)
        }
        ready.playback.onEpisodeFinished = { [weak self] episodeID in
            guard let self else { return }
            if self.lastObservedEpisodeID == episodeID {
                self.lastObservedEpisodeID = nil
            }
            let defaults = UserDefaults.standard
            let standalone = self.playback?.isStandalone == true
            // Editorial-only items do not own the restore pointer, including on finish.
            if standalone, episodeID != PrivateHPRPreview.playbackID { return }
            let finished = standalone ? PrivateHPRPreview.restoreMarker : episodeID.uuidString
            if defaults.string(forKey: PrivateHPRPreview.lastEpisodeKey) == finished {
                defaults.removeObject(forKey: PrivateHPRPreview.lastEpisodeKey)
            }
        }
        observePlaybackSideEffects(ready)
    }

    private func observePlaybackSideEffects(_ ready: Ready) {
        withObservationTracking { [weak self] in
            _ = self?.playback?.currentEpisode
            _ = self?.playback?.isPlaying
            _ = self?.playback?.duration
            _ = self?.playback?.rate
            // Not `position` itself: it ticks once a second while playing, far too often to drive
            // this loop from. `seekCount` instead reports exactly when the user jumped to a new
            // position (seek/skip/chapter-skip) — see `syncNowPlaying`, which reads `position` only
            // once `handlePlaybackSideEffects` has already decided to run.
            _ = self?.playback?.seekCount
            _ = self?.playback?.currentChapter
            _ = self?.playback?.chapters
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handlePlaybackSideEffects(ready)
                self.observePlaybackSideEffects(ready)
            }
        }
        handlePlaybackSideEffects(ready)
    }

    private func handlePlaybackSideEffects(_ ready: Ready) {
        let playback = ready.playback

        let tracksLibrarySession = playback.isPlaying && !playback.isStandalone
        if tracksLibrarySession != lastObservedIsPlaying {
            if tracksLibrarySession {
                startListeningSession(podcastID: playback.currentEpisode?.podcastID)
            } else {
                flushListeningSession()
            }
            lastObservedIsPlaying = tracksLibrarySession
            if !tracksLibrarySession { cloudSync.syncSoon() }
        }

        if let episode = playback.currentEpisode, episode.id != lastObservedEpisodeID {
            lastObservedEpisodeID = episode.id
            if !playback.isStandalone {
                UserDefaults.standard.set(episode.id.uuidString, forKey: PrivateHPRPreview.lastEpisodeKey)
                recordRecentlyPlayed(episode)
                Task { [weak self] in
                    guard let self else { return }
                    let chapters = await self.chapters(for: episode.id)
                    guard !chapters.isEmpty, playback.currentEpisode?.id == episode.id, !playback.isStandalone else { return }
                    playback.setChapters(chapters)
                }
            }
        }

        followStoredAudio(ready)

        // A preview resumed from any control (mini player, lock screen), including after it ended
        // and cleared its marker, is what relaunch restores, as it is after a card Play.
        if playback.isStandalone, playback.currentEpisode?.id == PrivateHPRPreview.playbackID, playback.isPlaying {
            UserDefaults.standard.set(PrivateHPRPreview.restoreMarker, forKey: PrivateHPRPreview.lastEpisodeKey)
        }

        syncNowPlaying(ready)

        Task { @MainActor in await SharedDataStore.shared.updateWidgetData() }

        pushWatchState()
    }

    /// Started again whenever the player's own copy changes, since a Play can bring in an old one.
    private func followStoredAudio(_ ready: Ready) {
        let playback = ready.playback
        let episode = playback.isStandalone ? nil : playback.currentEpisode
        guard episode?.id != storedAudioEpisode?.id || episode?.audioURL != storedAudioEpisode?.audioURL else { return }
        storedAudioTask?.cancel()
        storedAudioTask = nil
        storedAudioEpisode = episode.map { ($0.id, $0.audioURL) }
        guard let episode else { return }
        let stored = ready.store.observeEpisode(id: episode.id)
        storedAudioTask = Task { [weak playback] in
            do {
                for try await stored in stored {
                    guard !Task.isCancelled else { return }
                    if let stored { playback?.updateAudioURL(stored.audioURL, for: stored.id) }
                }
            } catch {
                // The observation stopped (e.g. the store closed); the player keeps the address it has.
            }
        }
    }

    private func syncNowPlaying(_ ready: Ready) {
        let playback = ready.playback
        guard let episode = playback.currentEpisode else {
            ready.nowPlaying.clear()
            return
        }

        let podcast = podcasts.first { $0.id == episode.podcastID }
        let chapter = playback.currentChapter.flatMap { current in
            playback.chapters.firstIndex(of: current).map { (title: current.title, index: $0, count: playback.chapters.count) }
        }
        ready.nowPlaying.update(
            title: episode.title,
            podcastTitle: playback.standalonePublisher
                ?? (playback.isStandalone && episode.id == PrivateHPRPreview.playbackID ? PrivateHPRPreview.publisher : podcast?.title),
            duration: playback.duration,
            elapsed: playback.position,
            rate: playback.isPlaying ? playback.rate : 0,
            defaultRate: playback.rate,
            chapter: chapter,
            artwork: nowPlayingArtworkCache[episode.id]
        )

        guard nowPlayingArtworkCache[episode.id] == nil,
              let artworkURL = episode.artworkURL ?? podcast?.artworkURL else { return }
        Task { [weak self] in
            guard let image = await Self.loadArtworkImage(from: artworkURL) else { return }
            await MainActor.run {
                guard let self, self.playback?.currentEpisode?.id == episode.id else { return }
                // MediaPlayer calls the request handler off the main thread, so it must not be main-actor isolated.
                self.nowPlayingArtworkCache[episode.id] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
                self.syncNowPlaying(ready)
            }
        }
    }

    private static func loadArtworkImage(from url: URL) async -> UIImage? {
        let request = URLRequest(url: SecureURL.upgraded(url), timeoutInterval: 5.0)
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return UIImage(data: data)
    }
}

// MARK: - Next track

extension AppModel {
    /// "Next track" in a queue: plays the episode after the current one, and sends the current one to the end of the
    /// queue with its position saved, so pressing Next again moves on through the queue instead of bouncing back.
    /// Returns whether it moved to the next episode; `false` when there was none, or a newer Play
    /// overtook this one.
    @discardableResult
    func skipToNextInQueue() async -> Bool {
        guard let playback, !playback.isStandalone, let readyStore, let current = playback.currentEpisode else { return false }
        let queue = (try? await readyStore.queue()) ?? []
        guard !playback.isStandalone, let index = queue.firstIndex(where: { $0.id == current.id }),
              index + 1 < queue.count else { return false }
        // `play` loads `next` (saving the current position first) and moves it to the front.
        guard await play(queue[index + 1], startPlaying: playback.isPlaying) else { return false }
        let request = playRequestCount
        await writeQueue(for: request) { await $0.moveToBottom(current.id) }
        return request == playRequestCount
    }

    /// What Play Next goes on to when `episodeID` can't play: the first later Queue entry with
    /// audio, as auto-play picks it.
    func nextPlayableInQueue(after episodeID: UUID) -> JimmyKit.Episode? {
        guard let playback, !playback.isStandalone else { return nil }
        let start = queue.firstIndex { $0.id == episodeID }.map { $0 + 1 } ?? 0
        return queue[start...].first { playback.resolveAudioURL($0) != nil }
    }

    /// Starts that episode, and sends the one that failed to the end of the queue, as Next does.
    func playNextInQueue(afterFailureOf episodeID: UUID) async {
        guard let next = nextPlayableInQueue(after: episodeID), await play(next) else { return }
        await writeQueue(for: playRequestCount) { await $0.moveToBottom(episodeID) }
    }
}

/// iOS may suspend the app when the old audio ends before the successor starts. This assertion
/// covers just that gap, without keeping the app awake during normal playback.
@MainActor
final class QueueHandoffBackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid
    private var deadline: Task<Void, Never>?

    isolated deinit { end() }

    static func begin() -> (@MainActor () -> Void)? {
        let handoff = QueueHandoffBackgroundTime()
        handoff.identifier = UIApplication.shared.beginBackgroundTask(withName: "Queue audio handoff") { [weak handoff] in
            // UIKit invokes the expiration handler on the main thread.
            MainActor.assumeIsolated { handoff?.end() }
        }
        guard handoff.identifier != .invalid else { return nil }
        handoff.deadline = Task { @MainActor [weak handoff] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            handoff?.end()
        }
        return { handoff.end() }
    }

    private func end() {
        let active = identifier
        identifier = .invalid
        deadline?.cancel()
        deadline = nil
        if active != .invalid { UIApplication.shared.endBackgroundTask(active) }
    }
}
