import Foundation

/// Turns raw output levels into a 0...1 value that moves like speech: it rises fast on a syllable
/// and falls back slower between words, so a view driven by it pulses instead of flickering.
///
/// The scale adapts to the episode: the top follows the loudest recent level and sinks slowly, so a
/// quietly mastered show moves as much as a loud one.
public nonisolated struct LevelEnvelope: Sendable {
    /// Seconds to cover most of the way up to a louder level.
    public static let attack: TimeInterval = 0.05
    /// Seconds to cover most of the way down to a quieter level.
    public static let release: TimeInterval = 0.2
    /// dB below the top that reads as 0.
    public static let rangeDB: Double = 30
    /// The top never sinks below this, so near-silence doesn't stretch to a full pulse.
    public static let minimumTopDB: Double = -30
    /// dB per second the top sinks once the episode gets quieter.
    public static let topDecayPerSecond: Double = 3

    public private(set) var value: Double = 0
    private var topDB = minimumTopDB

    public init() {}

    /// Folds in `rms` (linear, as `Playback.outputLevel` reports it) after `elapsed` seconds and
    /// returns the new value.
    @discardableResult
    public mutating func update(rms: Float, elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return value }
        let levelDB = rms > 0 && rms.isFinite ? 20 * log10(Double(rms)) : -.infinity
        topDB = max(Self.minimumTopDB, max(levelDB, topDB - Self.topDecayPerSecond * elapsed))
        let target = min(1, max(0, (levelDB - (topDB - Self.rangeDB)) / Self.rangeDB))
        let timeConstant = target > value ? Self.attack : Self.release
        value += (target - value) * (1 - exp(-elapsed / timeConstant))
        // Settle exactly at rest, so a caller can tell the pulse has stopped.
        if target == 0, value < 0.001 { value = 0 }
        return value
    }
}
