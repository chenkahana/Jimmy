import Foundation

/// The minimal surface `Playback` needs from a media player. Lets tests substitute a fake
/// engine instead of driving real `AVPlayer`/`AVAudioSession` machinery.
public protocol PlayerEngine: AnyObject {
    /// Playback rate; 1.0 is normal speed. Setting it while playing should take effect immediately.
    var rate: Float { get set }

    /// Output volume, 0...1. Used for the sleep timer's fade-out; 1.0 is full volume.
    var volume: Float { get set }

    /// How episodes are leveled in loudness (the "Volume boost" setting). Takes effect on the
    /// loaded item at once and on every item loaded after.
    var volumeBoost: VolumeBoost { get set }

    /// Whether the light voice EQ ("Voice clarity") is applied. Takes effect like `volumeBoost`.
    var voiceClarity: Bool { get set }

    /// Whether to measure `outputLevel`. Off by default; turn it on only while something shows the level.
    var isMeteringLevel: Bool { get set }

    /// RMS of the audio just played, 0...1 linear, while `isMeteringLevel` is on; 0 otherwise.
    var outputLevel: Float { get }

    var measuredLUFS: Double? { get set }
    var learnedLUFS: Double? { get }

    /// Current playback position, in seconds.
    var currentTime: TimeInterval { get }

    /// Duration of the loaded item, once known. `nil` before the item is ready.
    var duration: TimeInterval? { get }

    /// Called periodically (about once a second) while an item is loaded, with the current position.
    /// `async` so `Playback` can await its own save-to-store work instead of spawning a detached
    /// fire-and-forget task for it.
    var onTimeUpdate: ((TimeInterval) async -> Void)? { get set }

    var onSilenceBoundary: ((TimeInterval) -> Void)? { get set }

    /// Called once, when the duration of a newly-loaded item becomes known.
    var onDurationAvailable: ((TimeInterval) -> Void)? { get set }

    /// Called when playback reaches the end of the loaded item.
    var onEndOfItem: (() async -> Void)? { get set }

    /// Load a new item for playback, replacing whatever was loaded before. Does not start playing.
    /// `startPosition` is where a resumed episode should pick up (0 for a fresh one); a real
    /// implementation defers actually seeking there, and reporting any `onTimeUpdate` ticks, until
    /// the item is ready to play, instead of a seek issued too early silently dropping.
    func load(url: URL, startPosition: TimeInterval)

    var supportsNativeContinuation: Bool { get }

    /// Prepare one successor on the same native transport. Nil clears the staged item.
    func stageNextEpisode(_ id: UUID?, url: URL?)

    /// Adopt the exact item that native playback already advanced to, without restarting sound.
    func adoptAutoAdvancedEpisode(_ id: UUID) -> Bool

    /// Start/resume playback of the loaded item.
    func play()

    /// Pause playback.
    func pause()

    /// Move the playhead to `time`, in seconds.
    func seek(to time: TimeInterval)

    func setSilenceRanges(_ ranges: [SilenceRange], enabled: Bool)
}

public extension PlayerEngine {
    var supportsNativeContinuation: Bool { false }
    func stageNextEpisode(_ id: UUID?, url: URL?) {}
    func adoptAutoAdvancedEpisode(_ id: UUID) -> Bool { false }
}
