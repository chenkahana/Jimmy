import Foundation
import AVFoundation

/// The real `PlayerEngine`, backed by `AVPlayer`. Available on every platform JimmyKit targets
/// (AVFoundation ships on iOS, watchOS, and macOS), so it needs no `#if os(...)` guard — unlike
/// the lock-screen/remote-command/audio-session integrations, which are iOS/MediaPlayer-only.
public final class AVPlayerEngine: PlayerEngine {
    public var onTimeUpdate: ((TimeInterval) async -> Void)?
    public var onSilenceBoundary: ((TimeInterval) -> Void)?
    public var onDurationAvailable: ((TimeInterval) -> Void)?
    public var onEndOfItem: (() async -> Void)?
    public var onItemFailed: (() async -> Void)?

    public var rate: Float = 1.0 {
        didSet {
            // `AVPlayer.play()` resets `rate` to `defaultRate` on iOS 16+, so a custom speed only
            // sticks if `defaultRate` is kept in sync too — not just `rate` itself.
            player?.defaultRate = rate
            applyPitchAlgorithm()
            if isPlayingFlag { player?.rate = rate }
        }
    }

    public var volume: Float = 1.0 {
        didSet { player?.volume = volume }
    }

    public var volumeBoost: VolumeBoost = VolumeBoost.defaultLevel {
        didSet {
            guard volumeBoost != oldValue else { return }
            applyVolumeBoost()
        }
    }

    public var voiceClarity: Bool = false {
        didSet {
            guard voiceClarity != oldValue else { return }
            applyVolumeBoost()
        }
    }

    public var isMeteringLevel = false {
        didSet {
            guard isMeteringLevel != oldValue else { return }
            #if canImport(MediaToolbox)
            loudnessState?.setMetering(isMeteringLevel)
            #endif
            applyVolumeBoost()
        }
    }

    public var outputLevel: Float {
        #if canImport(MediaToolbox)
        loudnessState?.outputLevel ?? 0
        #else
        0
        #endif
    }

    public var measuredLUFS: Double? {
        didSet {
            guard measuredLUFS != oldValue else { return }
            #if canImport(MediaToolbox)
            loudnessState?.update(boost: volumeBoost, voiceClarity: voiceClarity, measuredLUFS: measuredLUFS)
            #endif
        }
    }

    public var learnedLUFS: Double? {
        #if canImport(MediaToolbox)
        loudnessState?.estimatedLUFS
        #else
        nil
        #endif
    }

    public var currentTime: TimeInterval {
        player?.currentTime().seconds ?? 0
    }

    public private(set) var duration: TimeInterval?

    private var player: AVPlayer?
    /// The item `player` currently plays, kept to identity-check every callback (duration load,
    /// end-of-item, periodic time) against — closures below capture the `item`/`player` that were
    /// current when they were installed, so a stale callback from a since-replaced item (e.g. a
    /// fast `load(next)` right after this one) can't leak a reading into the new item's state.
    private(set) var currentItem: AVPlayerItem?
    private var timeObserver: Any?
    private var boundaryObserver: Any?
    private var silenceRanges: [SilenceRange] = []
    private var skipSilenceEnabled = false
    private var endOfItemObserver: NSObjectProtocol?
    private var failedToEndObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var isPlayingFlag = false
    #if canImport(MediaToolbox)
    /// The processing attached to `currentItem`, kept so a setting change can retune it live.
    private var loudnessState: LoudnessTapState?
    private var loudnessTask: Task<Void, Never>?
    #endif
    private var durationLoadTask: Task<Void, Never>?
    /// Where to seek once the current item becomes ready; set by `load`, consumed and cleared once
    /// applied.
    private var pendingStartPosition: TimeInterval = 0
    /// An item can be ready while its restore or latest user seek is still in flight.
    private var isItemReady = false
    private var seekGeneration: UInt64 = 0
    private var isSeeking = false
    private var seekTarget: TimeInterval = 0
    /// The current item's URL once that item failed. AVPlayer never recovers a failed item, so
    /// `play()` loads this again.
    private var failedURL: URL?
    /// A small tolerance lets AVPlayer use a nearby decoder entry point instead of decoding up to
    /// an exact sample. It is much smaller than either the scrubber's clock or the skip intervals.
    private static let seekTolerance = CMTime(seconds: 0.1, preferredTimescale: 600)

    public init() {}

    isolated deinit {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        if let boundaryObserver, let player {
            player.removeTimeObserver(boundaryObserver)
        }
        if let endOfItemObserver {
            NotificationCenter.default.removeObserver(endOfItemObserver)
        }
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
        }
        statusObserver?.invalidate()
        durationLoadTask?.cancel()
        #if canImport(MediaToolbox)
        loudnessTask?.cancel()
        #endif
    }

    public func load(url: URL, startPosition: TimeInterval) {
        tearDownCurrentItem()
        duration = nil
        isPlayingFlag = false
        pendingStartPosition = startPosition
        isItemReady = false

        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = PlaybackQuality.pitchAlgorithm(
            rate: rate,
            cheapProcessing: PlaybackQuality.prefersCheapProcessing
        )
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.volume = volume
        newPlayer.defaultRate = rate
        player = newPlayer
        currentItem = item

        applyVolumeBoost()
        updateSilenceBoundaryObserver()

        durationLoadTask = Task { @MainActor [weak self] in
            guard let loadedDuration = try? await item.asset.load(.duration) else { return }
            let seconds = loadedDuration.seconds
            guard seconds.isFinite, seconds > 0 else { return }
            guard let self, !Task.isCancelled, self.currentItem === item else { return }
            self.duration = seconds
            self.onDurationAvailable?(seconds)
        }

        // Defer the restore seek (and reporting any time update) until the item reports ready,
        // the way the old service's `seekWhenReady` did: seeking an item that isn't ready yet
        // silently drops the seek instead of queuing it.
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            guard status != .unknown else { return }
            Task { @MainActor [weak self] in
                if status == .failed {
                    await self?.handleFailure(of: observedItem, url: url)
                    return
                }
                guard let self, self.currentItem === observedItem, !self.isItemReady, self.failedURL == nil else { return }
                let restorePosition = self.pendingStartPosition
                self.pendingStartPosition = 0
                self.isItemReady = true
                if restorePosition > 0 {
                    self.performSeek(to: restorePosition)
                } else {
                    self.resumeIfRequested()
                }
            }
        }

        endOfItemObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentItem === item else { return }
                await self.onEndOfItem?()
            }
        }

        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.handleFailure(of: item, url: url) }
        }

        // Passing `queue: nil` delivers the block on the main queue.
        let interval = CMTime(seconds: 1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentItem === item, self.isItemReady, !self.isSeeking,
                      let seconds = self.player?.currentTime().seconds, seconds.isFinite else { return }
                // Read current time after the actor hop: a queued callback can otherwise carry a
                // pre-seek timestamp even after the latest seek completion already ran.
                await self.onTimeUpdate?(seconds)
            }
        }
    }

    /// Stops a failed item and keeps its position, as a not-yet-ready item does, for `play()`.
    private func handleFailure(of item: AVPlayerItem, url: URL) async {
        guard currentItem === item, failedURL == nil else { return }
        if isItemReady {
            let time = isSeeking ? seekTarget : currentTime
            pendingStartPosition = time.isFinite ? max(0, time) : 0
        }
        failedURL = url
        isItemReady = false
        seekGeneration &+= 1
        isSeeking = false
        pause()
        await onItemFailed?()
    }

    public func play() {
        if let failedURL { load(url: failedURL, startPosition: pendingStartPosition) }
        isPlayingFlag = true
        resumeIfRequested()
    }

    private func resumeIfRequested() {
        guard isItemReady, !isSeeking, isPlayingFlag else { return }
        player?.playImmediately(atRate: rate)
    }

    public func pause() {
        isPlayingFlag = false
        player?.pause()
    }

    public func seek(to time: TimeInterval) {
        guard time.isFinite, time >= 0, currentItem != nil else { return }
        guard isItemReady else {
            // A user seek before AVPlayer readiness supersedes the saved restore position.
            pendingStartPosition = time
            return
        }
        performSeek(to: time)
    }

    private func performSeek(to time: TimeInterval) {
        guard let player else { return }
        seekGeneration &+= 1
        let generation = seekGeneration
        isSeeking = true
        seekTarget = time
        let target = CMTime(seconds: time, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: Self.seekTolerance, toleranceAfter: Self.seekTolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == generation else { return }
                self.isSeeking = false
                // Retain the user's current intent, including Pause during a pending seek.
                self.resumeIfRequested()
                // Confirm the actual native position promptly even if playback remains paused.
                if let seconds = self.player?.currentTime().seconds, seconds.isFinite {
                    await self.onTimeUpdate?(seconds)
                }
            }
        }
    }

    public func setSilenceRanges(_ ranges: [SilenceRange], enabled: Bool) {
        silenceRanges = ranges
        skipSilenceEnabled = enabled
        updateSilenceBoundaryObserver()
    }

    private func removeBoundaryObserver() {
        if let boundaryObserver, let player {
            player.removeTimeObserver(boundaryObserver)
        }
        boundaryObserver = nil
    }

    static func boundaryTimes(for ranges: [SilenceRange]) -> [CMTime] {
        ranges.compactMap { range in
            guard range.start.isFinite, range.end.isFinite,
                  range.start >= 0,
                  range.duration > Playback.minimumSkipRemaining else { return nil }
            return CMTime(seconds: range.start, preferredTimescale: 600)
        }
    }

    private func updateSilenceBoundaryObserver() {
        removeBoundaryObserver()
        guard skipSilenceEnabled, let player, let item = currentItem else { return }
        let times = Self.boundaryTimes(for: silenceRanges).map(NSValue.init(time:))
        // AVPlayer raises NSInvalidArgumentException if `forTimes` is empty.
        guard !times.isEmpty else { return }
        boundaryObserver = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.currentItem === item, self.isItemReady, !self.isSeeking, self.isPlayingFlag,
                      let seconds = self.player?.currentTime().seconds, seconds.isFinite else { return }
                self.onSilenceBoundary?(seconds)
            }
        }
    }

    /// Whether the current item needs the audio tap: for volume boost, voice clarity or the level meter.
    private var needsTap: Bool {
        volumeBoost != .off || voiceClarity || isMeteringLevel
    }

    /// Attaches, retunes or removes the loudness processing on the current item to match
    /// `volumeBoost`, `voiceClarity` and `isMeteringLevel`. All off removes it, so there is no processing cost.
    /// Streams that expose no progressive audio track (HLS) get no tap and play as they did before.
    private func applyVolumeBoost() {
        #if canImport(MediaToolbox)
        guard let item = currentItem else { return }
        guard needsTap else {
            loudnessTask?.cancel()
            loudnessTask = nil
            loudnessState = nil
            item.audioMix = nil
            return
        }
        if let loudnessState {
            loudnessState.update(boost: volumeBoost, voiceClarity: voiceClarity, measuredLUFS: measuredLUFS)
            return
        }
        guard loudnessTask == nil else { return }
        loudnessTask = Task { @MainActor [weak self] in
            let track = try? await item.asset.loadTracks(withMediaType: .audio).first
            // The item, or the setting, may have changed while the track list loaded.
            guard let self, !Task.isCancelled, self.currentItem === item else { return }
            // An attempt that attaches nothing clears itself, so the next demand for the tap retries.
            defer { if self.loudnessState == nil { self.loudnessTask = nil } }
            guard let track, self.needsTap else { return }
            let state = LoudnessTapState(
                boost: self.volumeBoost,
                voiceClarity: self.voiceClarity,
                measuredLUFS: self.measuredLUFS,
                metering: self.isMeteringLevel
            )
            guard let mix = LoudnessTap.audioMix(for: track, state: state) else { return }
            item.audioMix = mix
            self.loudnessState = state
        }
        #endif
    }

    /// Keeps the pitch algorithm in step with the speed: a speed change re-picks it for the item
    /// that is already loaded.
    private func applyPitchAlgorithm() {
        currentItem?.audioTimePitchAlgorithm = PlaybackQuality.pitchAlgorithm(
            rate: rate,
            cheapProcessing: PlaybackQuality.prefersCheapProcessing
        )
    }

    private func tearDownCurrentItem() {
        seekGeneration &+= 1
        isSeeking = false
        durationLoadTask?.cancel()
        durationLoadTask = nil
        #if canImport(MediaToolbox)
        loudnessTask?.cancel()
        loudnessTask = nil
        loudnessState = nil
        #endif
        removeBoundaryObserver()
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endOfItemObserver {
            NotificationCenter.default.removeObserver(endOfItemObserver)
        }
        endOfItemObserver = nil
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
        }
        failedToEndObserver = nil
        failedURL = nil
        statusObserver?.invalidate()
        statusObserver = nil
        currentItem = nil
        isItemReady = false
        player?.pause()
        player = nil
    }
}
