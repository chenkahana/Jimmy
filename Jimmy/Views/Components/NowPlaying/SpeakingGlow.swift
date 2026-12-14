//
//  SpeakingGlow.swift
//  Jimmy
//

import SwiftUI
import JimmyKit

/// Makes the artwork "talk": while the episode plays, the light behind the cover brightens and grows with
/// the voices, and the cover swells a little with it. Paused or silent, both rest at the static glow. It
/// meters only while the artwork is on screen, the app is active and Reduce Motion is off: metering adds an
/// audio tap, which comes off again when this ends (unless volume boost or voice clarity still use it).
///
/// The level is read and set once a frame, with no animation in between: `LevelEnvelope` already moves it
/// smoothly, so the light follows the voice without stepping.
struct SpeakingArtwork: ViewModifier {
    let playback: Playback?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var level = 0.0

    private static let tick: TimeInterval = 1.0 / 60
    /// How often to look again while paused, to notice playback starting.
    private static let idleTick: TimeInterval = 0.25

    private var meters: Bool { playback != nil && !reduceMotion && scenePhase == .active }

    func body(content: Content) -> some View {
        content
            .environment(\.speakingLevel, level)
            .scaleEffect(1 + JimmyDesign.ArtworkGlow.speakingCoverScale * level)
            .task(id: meters) {
                guard meters, let playback else {
                    level = 0
                    return
                }
                playback.beginLevelMetering()
                defer { playback.endLevelMetering() }
                var envelope = LevelEnvelope()
                var last = Date()
                while !Task.isCancelled {
                    let isActive = playback.isPlaying || level > 0
                    try? await Task.sleep(for: .seconds(isActive ? Self.tick : Self.idleTick))
                    let now = Date()
                    // Paused, the tap holds its last reading, so fall back to rest instead.
                    let rms = playback.isPlaying ? playback.outputLevel : 0
                    let value = envelope.update(rms: rms, elapsed: now.timeIntervalSince(last))
                    last = now
                    if value != level { level = value }
                }
            }
    }
}

/// The light behind the cover: it grows and brightens with the level `SpeakingArtwork` meters.
struct SpeakingGlow: ViewModifier {
    @Environment(\.speakingLevel) private var level

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 + JimmyDesign.ArtworkGlow.speakingScale * level)
            .opacity(JimmyDesign.ArtworkGlow.opacity + JimmyDesign.ArtworkGlow.speakingOpacity * level)
    }
}

extension EnvironmentValues {
    /// How loud the playing episode is right now, 0...1, as `SpeakingArtwork` meters it. 0 outside it.
    @Entry var speakingLevel: Double = 0
}
