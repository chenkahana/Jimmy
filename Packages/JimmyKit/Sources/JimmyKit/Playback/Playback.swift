import Foundation
import Observation

/// Bounds for `Playback.setRate`.
public enum PlaybackSpeed {
    public static let min: Float = 0.5
    public static let max: Float = 3.0
}

/// A sleep timer mode: stop after a fixed duration, or stop at the end of the current episode.
public nonisolated enum SleepTimerMode: Sendable, Equatable {
    case duration(TimeInterval)
    case endOfEpisode
}

/// Owns playback of a single episode at a time: the underlying `PlayerEngine`, saved-position
/// bookkeeping, finished/auto-advance, sleep timer, and chapter navigation.
///
/// Collaborators (`PlayerEngine`, `ProgressStore`, `QueueSource`, `Clock`) are protocols so this
/// type can be driven entirely by fakes in tests, with no real `AVPlayer`/`AVAudioSession`/database
/// involved. Methods that persist to the store (`pause`, `seek`, `flush`, skip, chapter-skip,
/// `advanceToNextEpisode`, `load`) are `async` so callers — and tests — can await the save
/// completing, instead of this type spawning untracked background work for it.
@Observable
public final class Playback {
    // MARK: - Observable state

    public private(set) var currentEpisode: Episode?
    public var isStandalone: Bool { standalone != nil }
    public var standalonePublisher: String? { standalone?.publisher }
    public private(set) var isPlaying: Bool = false
    public private(set) var position: TimeInterval = 0
    public private(set) var duration: TimeInterval?
    public private(set) var rate: Float = 1.0
    public private(set) var currentChapter: Chapter?
    /// The loaded episode's chapters, in order; empty when it has none.
    public private(set) var chapters: [Chapter] = []
    public private(set) var sleepTimerMode: SleepTimerMode?
    public private(set) var sleepTimerRemaining: TimeInterval?
    /// Bumped on every `seek(to:)` (including skip/chapter-skip, which call it). `Playback`'s
    /// position itself ticks once a second while playing and is too noisy to drive Now Playing
    /// from directly; observing this instead lets a caller learn exactly when the user jumped to
    /// a new position, distinct from the engine's own ongoing playback ticks.
    public private(set) var seekCount = 0
    /// Whether playback jumps over the quiet stretches found by `AudioAnalyzer` ("Skip silence").
    /// Off by default.
    public private(set) var skipSilenceEnabled = false
    /// The loaded episode's quiet stretches; empty until it has been analyzed.
    public private(set) var silenceRanges: [SilenceRange] = []
    /// Seconds of silence skipped since this `Playback` was created.
    public private(set) var timeSaved: TimeInterval = 0

    // MARK: - Configuration

    public var skipForwardInterval: TimeInterval
    public var skipBackwardInterval: TimeInterval

    /// Installed by the iOS audio session controller. A failed activation leaves playback paused.
    @ObservationIgnored var activateAudioSessionForPlayback: () -> Bool = { true }

    /// Resolves the URL to actually play for an episode — e.g. substituting a downloaded file's
    /// local URL for its remote one. Defaults to the episode's own `audioURL`. Applied on every
    /// `load()`, including auto-advance and the remote "next track" command, not just a caller's
    /// direct `load` — so a downloaded episode plays from disk no matter how playback reaches it.
    public var resolveAudioURL: (Episode) -> URL? = { $0.audioURL }

    /// Called with the id of an episode that just finished (crossed `Progress.finishedThreshold`),
    /// whether or not there was a next episode to advance to. Not called on an ordinary pause/stop.
    /// The default is a no-op; `AppModel` uses it to clear `lastPlayingEpisodeID` immediately on
    /// finish, the way the old service did, instead of leaving it pointing at an episode that's
    /// already done until something else happens to overwrite it.
    public var onEpisodeFinished: (UUID) -> Void = { _ in }

    /// Looks up the stored quiet stretches for an episode. Applied on every `load()`. The default
    /// finds none, so skip silence does nothing until the app wires this to the store.
    public var silenceRangesProvider: (UUID) async -> [SilenceRange] = { _ in [] }

    public var audioAnalysisProvider: (UUID) async -> AudioAnalysis? = { _ in nil }
    public var saveLearnedLoudness: (UUID, Double) async -> Void = { _, _ in }

    /// UserDefaults key for the Skip silence setting (a Bool, off by default).
    public static let skipSilenceDefaultsKey = "skipSilence"

    /// A skip only fires this far before a range ends, so a tick that lands on the very end of a
    /// range does not seek for nothing.
    static let minimumSkipRemaining: TimeInterval = 0.05
    static let boundaryLeadTolerance: TimeInterval = 0.02

    /// Minimum spacing between throttled position saves while playing.
    public static let saveInterval: TimeInterval = 5

    /// How long before a `.duration` sleep timer fires that volume starts fading to 0.
    public static let sleepTimerFadeOutDuration: TimeInterval = 30

    // MARK: - Collaborators

    private let engine: PlayerEngine
    private let progressStore: ProgressStore
    private let queueSource: QueueSource
    private let clock: Clock

    // MARK: - Private state

    private struct Standalone {
        let file: URL
        let publisher: String?
        let startPosition: TimeInterval
        let savePosition: (TimeInterval) -> Void
    }

    private struct PreparedSuccessor {
        let episode: Episode
        let url: URL
        let analysis: AudioAnalysis?
        let ranges: [SilenceRange]
    }

    @ObservationIgnored private var prepareSuccessorTask: Task<Void, Never>?
    @ObservationIgnored private var preparedSuccessor: PreparedSuccessor?
    private var standalone: Standalone?
    private var hasLoadedPlayableItem = false
    private var lastSaveAt: Date?
    private var sleepTimerEndDate: Date?
    private var hasCompleteAnalysis = false
    private var lastPersistedLearnedLUFS: Double?
    private var pendingSkipEnd: TimeInterval?
    private var lastSkippedRange: SilenceRange?
    /// Counts `load` calls, so a load that a newer one overtook while it waited can stand down.
    private var loadCount = 0
    private var levelMeteringRequests = 0
    /// Whether the newest load is still looking up; an overtaken load still running doesn't count.
    private var newestLoadPending = false
    /// The load whose episode is current; a replay of the same episode is a different load.
    private var installedLoad = 0
    /// The finished row saved for the installed load's episode. A flush — from a load that starts
    /// afterwards, a pause, or the app going to the background — saves this row again instead of
    /// the live position, so it can't save the episode as unfinished, and it retries the row if
    /// that save didn't land. A seek clears it, since that means listening to it again.
    private var finished: (load: Int, progress: Progress)?

    public init(
        engine: PlayerEngine,
        progressStore: ProgressStore,
        queueSource: QueueSource,
        clock: Clock = SystemClock(),
        skipForwardInterval: TimeInterval = 15,
        skipBackwardInterval: TimeInterval = 15
    ) {
        self.engine = engine
        self.progressStore = progressStore
        self.queueSource = queueSource
        self.clock = clock
        self.skipForwardInterval = skipForwardInterval
        self.skipBackwardInterval = skipBackwardInterval

        engine.onTimeUpdate = { [weak self] time in await self?.handleTimeUpdate(time) }
        engine.onSilenceBoundary = { [weak self] time in self?.handleSilenceBoundary(time) }
        engine.onDurationAvailable = { [weak self] newDuration in self?.handleDurationAvailable(newDuration) }
        engine.onEndOfItem = { [weak self] in await self?.handleEndOfItem() }
    }

    // MARK: - Loading

    /// Load `episode` for playback, restoring saved progress and optionally starting playback.
    /// Flushes any pending save for the previously-loaded episode first.
    ///
    /// Resumes at `progress.position` unconditionally — an episode only starts over at 0:00 when
    /// it actually just finished, because `finishCurrentEpisode` saves its position as 0. (An
    /// episode merely in its last few percent, or one the legacy "played" flag was set on by the
    /// one-time migration, keeps its saved position instead of restarting.)
    ///
    /// The last load called wins: one that a newer load or `stop()` overtook while it looked up
    /// progress and analysis, or whose `canCommit` turned false meanwhile, changes nothing and
    /// returns `false`.
    /// Returns whether this call handed the engine a media item for `episode`: false also when the
    /// episode has no playable URL (`currentEpisode` still names it, unless a standalone item is
    /// installed: that stays current, paused). True says nothing about a remote stream being
    /// buffered or ready.
    @discardableResult
    public func load(
        episode: Episode,
        chapters: [Chapter] = [],
        startPlaying: Bool = false,
        canCommit: () -> Bool = { true }
    ) async -> Bool {
        await loadConfigured(episode: episode, chapters: chapters, startPlaying: startPlaying, canCommit: canCommit)
    }

    /// Plays a verified local media copy without consulting or writing Store progress or Queue.
    /// Its private position sink is independent of the user’s library and queue.
    @discardableResult
    public func loadStandalone(
        episode: Episode,
        file: URL,
        position: TimeInterval,
        startPlaying: Bool,
        publisher: String? = nil,
        canCommit: () -> Bool = { true },
        savePosition: @escaping (TimeInterval) -> Void
    ) async -> Bool {
        guard file.isFileURL, position.isFinite, position >= 0 else { return false }
        return await loadConfigured(
            episode: episode, chapters: [], startPlaying: startPlaying,
            standalone: Standalone(file: file, publisher: publisher, startPosition: position, savePosition: savePosition),
            canCommit: canCommit
        )
    }

    @discardableResult
    private func loadConfigured(
        episode: Episode, chapters: [Chapter], startPlaying: Bool,
        standalone newStandalone: Standalone? = nil, canCommit: () -> Bool = { true }
    ) async -> Bool {
        loadCount += 1
        let load = loadCount
        clearPreparedSuccessor()
        newestLoadPending = true
        defer {
            if load == loadCount {
                newestLoadPending = false
                queueDidChange()
            }
        }
        let seeksBefore = seekCount
        await flush()

        let analysis: AudioAnalysis?
        let ranges: [SilenceRange]
        let progress: Progress?
        if newStandalone == nil {
            analysis = await audioAnalysisProvider(episode.id)
            if let analysis {
                ranges = analysis.silenceRanges
            } else {
                ranges = await silenceRangesProvider(episode.id)
            }
            // Progress last, so a seek made while the analysis lookups ran is what this resumes from.
            progress = await progressStore.loadProgress(for: episode.id)
        } else {
            analysis = nil
            ranges = []
            progress = nil
        }
        guard load == loadCount, canCommit() else { return false }
        let url = newStandalone?.file ?? resolveAudioURL(episode)
        // A library episode with nothing to play can't take over the standalone item the engine
        // still holds: published over it, that item would play and finish as the library episode.
        if url == nil, standalone != nil {
            engine.pause()
            isPlaying = false
            return false
        }
        // Reloading the episode that's playing keeps a seek made meanwhile, even if its save
        // hadn't landed when progress was read.
        // An end after that seek wins: the finished episode starts over at its saved 0.
        let keepsSeek = newStandalone == nil && standalone == nil
            && currentEpisode?.id == episode.id && seekCount != seeksBefore
            && finished?.load != installedLoad

        // Nothing from here on awaits, so the episode Playback publishes, saves progress under
        // and finishes is always the one the engine holds.
        standalone = newStandalone
        currentEpisode = episode
        installedLoad = load
        self.chapters = chapters
        position = newStandalone?.startPosition ?? (keepsSeek ? position : progress?.position ?? 0)
        duration = progress?.duration ?? episode.duration
        lastSaveAt = nil
        updateCurrentChapter()
        silenceRanges = ranges
        hasCompleteAnalysis = analysis.map { !$0.isStreamEstimate } ?? false
        lastPersistedLearnedLUFS = nil
        clearPendingSkip()
        engine.measuredLUFS = analysis?.integratedLUFS
        engine.setSilenceRanges([], enabled: skipSilenceEnabled)

        isPlaying = false
        hasLoadedPlayableItem = url != nil
        guard let url else {
            engine.pause()
            return false
        }

        // The engine defers actually seeking to `position` until the item reports ready, instead
        // of `Playback` seeking here immediately: a seek issued before that silently drops, and an
        // `onTimeUpdate` tick that arrives before it lands would otherwise report (and get saved
        // as) position 0, overwriting the real saved position.
        engine.load(url: url, startPosition: position)
        engine.rate = rate
        engine.setSilenceRanges(silenceRanges, enabled: skipSilenceEnabled)

        if startPlaying { play() }
        return true
    }

    // MARK: - Transport

    public func play() {
        guard hasLoadedPlayableItem, activateAudioSessionForPlayback() else { return }
        // A `.duration` timer that elapsed while paused shouldn't immediately re-pause what the
        // user just explicitly resumed; quietly drop it instead; the end-of-episode variant has no
        // end date to go stale this way.
        if let sleepTimerEndDate, sleepTimerEndDate <= clock.now() {
            cancelSleepTimer()
        }
        engine.rate = rate
        engine.play()
        isPlaying = true
        queueDidChange()
    }

    /// Call when the Store publishes a new ordered Queue. Invalidate a successor immediately so a
    /// removed or moved item cannot play at EOF while fresh preparation is pending.
    public func queueDidChange(_ episodes: [Episode]? = nil) {
        guard engine.supportsNativeContinuation else { return }
        guard isPlaying, !newestLoadPending, !isStandalone, hasLoadedPlayableItem,
              sleepTimerMode != .endOfEpisode, let episodeID = currentEpisode?.id else {
            clearPreparedSuccessor()
            return
        }
        let knownNext = episodes.flatMap { episodes -> (Episode, URL)? in
            let upcoming = episodes.firstIndex { $0.id == episodeID }
                .map { episodes.suffix(from: $0 + 1) } ?? episodes[...]
            return firstPlayableSuccessor(upcoming, after: episodeID)
        }
        if let knownNext, let preparedSuccessor,
           knownNext.0.id == preparedSuccessor.episode.id, knownNext.1 == preparedSuccessor.url {
            return
        }
        clearPreparedSuccessor()
        if episodes != nil && knownNext == nil { return }
        let load = installedLoad
        prepareSuccessorTask = Task { [weak self] in
            guard let self else { return }
            let selected: (Episode, URL)?
            if let knownNext { selected = knownNext }
            else {
                let upcoming = await queueSource.upcomingEpisodes(after: episodeID)
                selected = firstPlayableSuccessor(upcoming[...], after: episodeID)
            }
            guard !Task.isCancelled, let (next, url) = selected else { return }
            let progress = await progressStore.loadProgress(for: next.id)
            // Preserve the existing restore seek for episodes that were already in progress.
            guard !Task.isCancelled, (progress?.position ?? 0) == 0 else { return }
            let analysis = await audioAnalysisProvider(next.id)
            let ranges: [SilenceRange]
            if let analysis { ranges = analysis.silenceRanges }
            else { ranges = await silenceRangesProvider(next.id) }
            guard !Task.isCancelled, installedLoad == load, isPlaying, !newestLoadPending,
                  sleepTimerMode != .endOfEpisode, resolveAudioURL(next) == url else { return }
            preparedSuccessor = PreparedSuccessor(episode: next, url: url, analysis: analysis, ranges: ranges)
            engine.stageNextEpisode(next.id, url: url)
        }
    }

    private func firstPlayableSuccessor(_ episodes: ArraySlice<Episode>, after episodeID: UUID) -> (Episode, URL)? {
        for candidate in episodes where candidate.id != episodeID {
            if let url = resolveAudioURL(candidate) { return (candidate, url) }
        }
        return nil
    }

    private func clearPreparedSuccessor() {
        prepareSuccessorTask?.cancel()
        prepareSuccessorTask = nil
        preparedSuccessor = nil
        engine.stageNextEpisode(nil, url: nil)
    }

    public func pause() async {
        clearPendingSkip()
        engine.pause()
        clearPreparedSuccessor()
        isPlaying = false
        await flush()
    }

    public func togglePlayPause() async {
        if isPlaying {
            await pause()
        } else {
            play()
        }
    }

    /// Unload the current episode entirely: flushes its position, pauses the engine, and clears
    /// `currentEpisode` (so Now Playing and the mini player stop showing it). Used when whatever's
    /// playing is no longer available (e.g. its podcast was unsubscribed) — unlike `pause()`,
    /// which keeps `currentEpisode` so playback can resume.
    public func stop() async {
        loadCount += 1
        newestLoadPending = false
        clearPreparedSuccessor()
        await flush()
        engine.pause()
        isPlaying = false
        currentEpisode = nil
        hasLoadedPlayableItem = false
        standalone = nil
        position = 0
        duration = nil
        chapters = []
        currentChapter = nil
        silenceRanges = []
        hasCompleteAnalysis = false
        lastPersistedLearnedLUFS = nil
        clearPendingSkip()
        engine.measuredLUFS = nil
        engine.setSilenceRanges([], enabled: skipSilenceEnabled)
        cancelSleepTimer()
    }

    public func seek(to time: TimeInterval) async {
        clearPendingSkip()
        let clamped = clampedPosition(time)
        engine.seek(to: clamped)
        position = clamped
        finished = nil
        seekCount += 1
        updateCurrentChapter()
        await flush()
    }

    public func skipForward() async {
        await seek(to: position + skipForwardInterval)
    }

    public func skipBackward() async {
        await seek(to: position - skipBackwardInterval)
    }

    /// Set playback speed, clamped to `PlaybackSpeed.min...max`.
    public func setRate(_ newRate: Float) {
        rate = min(PlaybackSpeed.max, max(PlaybackSpeed.min, newRate))
        engine.rate = rate
    }

    /// Set how episodes are leveled in loudness (the "Volume boost" setting).
    public func setVolumeBoost(_ boost: VolumeBoost) {
        engine.volumeBoost = boost
    }

    /// Start measuring the output level, for a view that shows it. Balance every call with
    /// `endLevelMetering()`: metering stays on while any caller still wants it, since it adds an
    /// audio tap.
    public func beginLevelMetering() {
        levelMeteringRequests += 1
        engine.isMeteringLevel = true
    }

    /// Release one `beginLevelMetering()`. Metering stops once every caller has released it.
    public func endLevelMetering() {
        levelMeteringRequests = max(0, levelMeteringRequests - 1)
        engine.isMeteringLevel = levelMeteringRequests > 0
    }

    /// RMS of the audio just played, 0...1 linear, while level metering is on. Not observed: poll it.
    public var outputLevel: Float {
        engine.outputLevel
    }

    /// Turn the light voice EQ ("Voice clarity") on or off.
    public func setVoiceClarity(_ enabled: Bool) {
        engine.voiceClarity = enabled
    }

    /// Turn skip silence on or off.
    public func setSkipSilence(_ enabled: Bool) {
        skipSilenceEnabled = enabled
        if !enabled { clearPendingSkip() }
        engine.setSilenceRanges(silenceRanges, enabled: enabled)
    }

    /// Hand `Playback` the quiet stretches of the loaded episode, e.g. when analysis finishes
    /// while it plays. Ignored if another episode is loaded by now.
    public func setSilenceRanges(_ ranges: [SilenceRange], for episodeID: UUID) {
        guard currentEpisode?.id == episodeID else { return }
        silenceRanges = ranges
        engine.setSilenceRanges(ranges, enabled: skipSilenceEnabled)
    }

    public func applyAudioAnalysis(_ analysis: AudioAnalysis) {
        guard currentEpisode?.id == analysis.episodeID else { return }
        silenceRanges = analysis.silenceRanges
        if !analysis.isStreamEstimate {
            hasCompleteAnalysis = true
        }
        engine.measuredLUFS = analysis.integratedLUFS
        engine.setSilenceRanges(silenceRanges, enabled: skipSilenceEnabled)
    }

    /// UserDefaults key for the Voice clarity setting (a Bool, off by default).
    public static let voiceClarityDefaultsKey = "voiceClarity"

    /// Move to the next queued episode without marking the current one finished.
    /// Leaves the queue order alone; the app's "next track" uses `AppModel.skipToNextInQueue`, which also reorders it.
    public func advanceToNextEpisode() async {
        guard !isStandalone, let episode = currentEpisode, let next = await queueSource.episode(after: episode.id), !isStandalone else { return }
        await load(episode: next, startPlaying: isPlaying)
    }

    /// Save the current position immediately, bypassing the throttle. Call on pause, seek,
    /// episode change, and when the app is about to enter the background.
    public func flush() async {
        guard let episode = currentEpisode else { return }
        if let finished, finished.load == installedLoad {
            await progressStore.saveProgress(finished.progress)
            return
        }
        let now = clock.now()
        lastSaveAt = now
        await persist(episodeID: episode.id, at: now)
        await persistLearnedLoudnessIfNeeded(for: episode.id)
    }

    // MARK: - Sleep timer

    public func startSleepTimer(_ mode: SleepTimerMode) {
        sleepTimerMode = mode
        switch mode {
        case .duration(let seconds):
            sleepTimerEndDate = clock.now().addingTimeInterval(seconds)
            sleepTimerRemaining = seconds
        case .endOfEpisode:
            sleepTimerEndDate = nil
            sleepTimerRemaining = nil
            clearPreparedSuccessor()
        }
    }

    public func cancelSleepTimer() {
        let wasEpisodeTimer = sleepTimerMode == .endOfEpisode
        sleepTimerMode = nil
        sleepTimerEndDate = nil
        sleepTimerRemaining = nil
        engine.volume = 1.0
        if wasEpisodeTimer { queueDidChange() }
    }

    /// Push a running `.duration` timer's end date back by `seconds`. A no-op without an active
    /// `.duration` timer (there's no end date to extend for `.endOfEpisode`).
    public func extendSleepTimer(by seconds: TimeInterval) {
        guard let sleepTimerEndDate else { return }
        self.sleepTimerEndDate = sleepTimerEndDate.addingTimeInterval(seconds)
        sleepTimerRemaining = self.sleepTimerEndDate?.timeIntervalSince(clock.now())
    }

    // MARK: - Chapters

    /// Chapters that arrive after `load` (read from the store or the feed) for the episode already loaded.
    public func setChapters(_ chapters: [Chapter]) {
        self.chapters = chapters.sorted { $0.start < $1.start }
        updateCurrentChapter()
    }

    public func nextChapter() -> Chapter? {
        guard !chapters.isEmpty else { return nil }
        guard let current = currentChapter, let index = chapters.firstIndex(of: current) else {
            return chapters.first
        }
        let nextIndex = index + 1
        return nextIndex < chapters.count ? chapters[nextIndex] : nil
    }

    public func previousChapter() -> Chapter? {
        guard !chapters.isEmpty else { return nil }
        guard let current = currentChapter, let index = chapters.firstIndex(of: current) else {
            return nil
        }
        return index > 0 ? chapters[index - 1] : nil
    }

    public func skipToNextChapter() async {
        if let next = nextChapter() { await seek(to: next.start) }
    }

    public func skipToPreviousChapter() async {
        if let previous = previousChapter() { await seek(to: previous.start) }
    }

    // MARK: - Engine callbacks

    private func handleTimeUpdate(_ time: TimeInterval) async {
        if shouldIgnoreDuringPendingSkip(at: time) { return }
        position = time
        skipSilenceIfNeeded(at: time, tolerance: 0)
        updateCurrentChapter()
        await checkSleepTimer()
        await throttledSave()
    }

    private func handleSilenceBoundary(_ time: TimeInterval) {
        guard skipSilenceEnabled, isPlaying else { return }
        if shouldIgnoreDuringPendingSkip(at: time) { return }
        skipSilenceIfNeeded(at: time, tolerance: Self.boundaryLeadTolerance)
    }

    private func handleDurationAvailable(_ newDuration: TimeInterval) {
        duration = newDuration
    }

    private func handleEndOfItem() async {
        guard currentEpisode != nil else { return }

        if sleepTimerMode == .endOfEpisode || sleepTimerEndDate.map({ $0 <= clock.now() }) == true {
            isPlaying = false
            clearPreparedSuccessor()
            cancelSleepTimer()
            engine.pause()
            await finishCurrentEpisode(thenAdvance: false)
            return
        }

        if await finishWithNativeContinuation() { return }
        isPlaying = false
        clearPreparedSuccessor()
        await finishCurrentEpisode(thenAdvance: true)
    }

    /// Native transport has already crossed EOF. Publish its exact next item without opening a
    /// new player or activating the audio session; old-episode persistence must not delay audio.
    private func finishWithNativeContinuation() async -> Bool {
        guard isPlaying, !newestLoadPending, let endedEpisode = currentEpisode,
              let next = preparedSuccessor, resolveAudioURL(next.episode) == next.url else { return false }
        let endedDuration = duration
        let learned = !hasCompleteAnalysis && engine.measuredLUFS == nil ? engine.learnedLUFS : nil
        let persisted = lastPersistedLearnedLUFS
        guard engine.adoptAutoAdvancedEpisode(next.episode.id) else { return false }
        prepareSuccessorTask?.cancel()
        prepareSuccessorTask = nil
        preparedSuccessor = nil

        loadCount += 1
        installedLoad = loadCount
        currentEpisode = next.episode
        let nativeTime = engine.currentTime
        position = nativeTime.isFinite ? max(0, nativeTime) : 0
        duration = next.episode.duration
        chapters = []
        currentChapter = nil
        lastSaveAt = nil
        finished = nil
        silenceRanges = next.ranges
        hasCompleteAnalysis = next.analysis.map { !$0.isStreamEstimate } ?? false
        lastPersistedLearnedLUFS = nil
        clearPendingSkip()
        engine.measuredLUFS = next.analysis?.integratedLUFS
        engine.setSilenceRanges(next.ranges, enabled: skipSilenceEnabled)
        let progress = Progress(episodeID: endedEpisode.id, position: 0, duration: endedDuration,
                                isFinished: true, updatedAt: clock.now())
        onEpisodeFinished(endedEpisode.id)
        queueDidChange()
        if let learned, learned.isFinite, learned != persisted {
            await saveLearnedLoudness(endedEpisode.id, learned)
        }
        await progressStore.saveProgress(progress)
        await queueSource.removeFinished(endedEpisode.id)
        return true
    }

    // MARK: - Helpers

    private func finishCurrentEpisode(thenAdvance advance: Bool) async {
        guard let episode = currentEpisode else { return }
        // Any load newer than this end, or still pending from before it, decides what plays next.
        let owner = newestLoadPending ? nil : loadCount
        let ended = installedLoad
        let seeksAtEnd = seekCount
        let endedDuration = duration
        clearPendingSkip()
        if let standalone {
            // Pause before rewinding so the finished preview doesn't start over on its own.
            engine.pause()
            isPlaying = false
            position = 0
            engine.seek(to: 0)
            standalone.savePosition(0)
            onEpisodeFinished(episode.id)
            return
        }
        await persistLearnedLoudnessIfNeeded(for: episode.id)

        // Matches the old service: a finished episode's saved position resets to 0, so it starts
        // over next time rather than reopening at the end.
        let finishedProgress = Progress(
            episodeID: episode.id,
            position: 0,
            duration: endedDuration,
            isFinished: true,
            updatedAt: clock.now()
        )
        await progressStore.saveProgress(finishedProgress)
        // A seek while that saved means listening again, so it stays open to saves.
        if installedLoad == ended, seekCount == seeksAtEnd { finished = (ended, finishedProgress) }
        await queueSource.removeFinished(episode.id)
        onEpisodeFinished(episode.id)

        guard advance, owner == loadCount else { return }
        let upcoming = await queueSource.upcomingEpisodes(after: episode.id)
        guard owner == loadCount else { return }
        // A valid feed item can have no enclosure. Keep the entry in the library and Queue, but
        // don't install it and leave transport paused while a playable episode is still next up.
        guard let next = upcoming.first(where: { $0.id != episode.id && resolveAudioURL($0) != nil }) else { return }

        // Clear `currentEpisode` before `load(next)`: its own initial `flush()` reads
        // `currentEpisode`, and if it still pointed at the episode that just finished, it would
        // recompute and persist that episode's `isFinished` from the live `position`/`duration` —
        // overwriting the just-saved finished row with `isFinished: false` whenever `duration`
        // isn't known, or `position` hadn't caught up to it yet (as in the common case here, where
        // the end-of-item position is still whatever it was before this method zeroed it).
        currentEpisode = nil
        await load(episode: next, startPlaying: true)
    }

    private func clampedPosition(_ time: TimeInterval) -> TimeInterval {
        var clamped = max(0, time)
        if let duration, duration > 0 {
            clamped = min(clamped, duration)
        }
        return clamped
    }

    private func clearPendingSkip() {
        pendingSkipEnd = nil
        lastSkippedRange = nil
    }

    private func shouldIgnoreDuringPendingSkip(at time: TimeInterval) -> Bool {
        guard let pendingSkipEnd else { return false }
        if time >= pendingSkipEnd - Self.minimumSkipRemaining {
            clearPendingSkip()
            return false
        }
        if let skipped = lastSkippedRange, time >= skipped.start - Self.boundaryLeadTolerance {
            return true
        }
        clearPendingSkip()
        return false
    }

    /// If the playhead sits inside a quiet stretch, jump to its end and count the saved time. Goes
    /// straight to the engine: it is not a user seek, so it does not bump `seekCount` or flush.
    private func skipSilenceIfNeeded(at time: TimeInterval, tolerance: TimeInterval) {
        guard skipSilenceEnabled, isPlaying else { return }
        guard let range = silenceRanges.first(where: {
            $0.start - tolerance <= time && time < $0.end - Self.minimumSkipRemaining
        }) else { return }
        let target = clampedPosition(range.end)
        let effectiveStart = max(time, range.start)
        guard target > time, target - effectiveStart >= Self.minimumSkipRemaining else { return }
        timeSaved += target - effectiveStart
        pendingSkipEnd = target
        lastSkippedRange = range
        engine.seek(to: target)
        position = target
        updateCurrentChapter()
    }

    private func persistLearnedLoudnessIfNeeded(for episodeID: UUID) async {
        guard !isStandalone, !hasCompleteAnalysis,
              engine.measuredLUFS == nil,
              let learned = engine.learnedLUFS,
              learned.isFinite,
              lastPersistedLearnedLUFS != learned
        else { return }
        lastPersistedLearnedLUFS = learned
        await saveLearnedLoudness(episodeID, learned)
    }

    private func updateCurrentChapter() {
        currentChapter = chapters.last(where: { $0.start <= position })
    }

    private func throttledSave() async {
        guard isPlaying, let episode = currentEpisode else { return }
        let now = clock.now()
        if let lastSaveAt, now.timeIntervalSince(lastSaveAt) < Self.saveInterval { return }
        lastSaveAt = now
        await persist(episodeID: episode.id, at: now)
    }

    private func persist(episodeID: UUID, at date: Date) async {
        if let standalone {
            standalone.savePosition(position)
            return
        }
        let finished = Progress.isFinished(position: position, duration: duration)
        let progress = Progress(
            episodeID: episodeID,
            position: position,
            duration: duration,
            isFinished: finished,
            updatedAt: date
        )
        await progressStore.saveProgress(progress)
    }

    private func checkSleepTimer() async {
        guard let endDate = sleepTimerEndDate else { return }
        let remaining = endDate.timeIntervalSince(clock.now())
        if remaining <= 0 {
            cancelSleepTimer()
            await pause()
        } else {
            sleepTimerRemaining = remaining
            if remaining <= Self.sleepTimerFadeOutDuration {
                engine.volume = Float(remaining / Self.sleepTimerFadeOutDuration)
            }
        }
    }
}
