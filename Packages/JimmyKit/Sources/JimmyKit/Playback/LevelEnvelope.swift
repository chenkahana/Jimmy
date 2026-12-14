import Foundation

/// Turns raw output levels into a 0...1 value that moves like speech: it jumps up on a syllable and
/// drops back between words, and a last smoothing pass rounds off every turn, so a view driven by it
/// bumps with the voice without flickering or stepping.
///
/// The scale adapts to the episode: the top follows the loudest recent level and sinks slowly, so a
/// quietly mastered show moves as much as a loud one. It is curved, so loud syllables stand out
/// from the talk around them.
public nonisolated struct LevelEnvelope: Sendable {
    /// Seconds to cover most of the way up to a louder level.
    public static let attack: TimeInterval = 0.03
    /// Seconds to cover most of the way down to a quieter level.
    public static let release: TimeInterval = 0.12
    /// Seconds of the last, even smoothing pass, which turns the corners of the rises and falls into curves.
    public static let smoothing: TimeInterval = 0.04
    /// dB below the top that reads as 0.
    public static let rangeDB: Double = 20
    /// The power the 0...1 position in the range is raised to: above 1, the pauses between words sink
    /// further and the loud syllables stand out.
    public static let curve: Double = 1.6
    /// The top never sinks below this, so near-silence doesn't stretch to a full pulse.
    public static let minimumTopDB: Double = -36
    /// dB per second the top sinks once the episode gets quieter.
    public static let topDecayPerSecond: Double = 4

    public private(set) var value: Double = 0
    private var follower: Double = 0
    private var topDB = minimumTopDB

    public init() {}

    /// Folds in `rms` (linear, as `Playback.outputLevel` reports it) after `elapsed` seconds and
    /// returns the new value.
    @discardableResult
    public mutating func update(rms: Float, elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return value }
        let levelDB = rms > 0 && rms.isFinite ? 20 * log10(Double(rms)) : -.infinity
        topDB = max(Self.minimumTopDB, max(levelDB, topDB - Self.topDecayPerSecond * elapsed))
        let position = min(1, max(0, (levelDB - (topDB - Self.rangeDB)) / Self.rangeDB))
        let target = pow(position, Self.curve)
        let timeConstant = target > follower ? Self.attack : Self.release
        follower += (target - follower) * (1 - exp(-elapsed / timeConstant))
        value += (follower - value) * (1 - exp(-elapsed / Self.smoothing))
        // Settle exactly at rest, so a caller can tell the pulse has stopped.
        if target == 0, follower < 0.001, value < 0.001 {
            follower = 0
            value = 0
        }
        return value
    }
}
