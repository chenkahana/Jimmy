//
//  SpeakingGlow.swift
//  Jimmy
//

import SwiftUI
import JimmyKit

/// Makes the artwork glow "speak": it grows and brightens with the episode's loudness while it plays, and
/// rests at the static glow when paused. It meters only while the glow is on screen, the app is active and
/// Reduce Motion is off: metering adds an audio tap, which comes off again when this ends (unless volume
/// boost or voice clarity still use it).
struct SpeakingGlow: ViewModifier {
    let playback: Playback?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var level = 0.0

    private static let tick: TimeInterval = 1.0 / 30
    /// How often to look again while paused, to notice playback starting.
    private static let idleTick: TimeInterval = 0.25

    private var meters: Bool { playback != nil && !reduceMotion && scenePhase == .active }

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 + JimmyDesign.ArtworkGlow.speakingScale * level)
            .opacity(JimmyDesign.ArtworkGlow.opacity + JimmyDesign.ArtworkGlow.speakingOpacity * level)
            .task(id: meters) {
                guard meters, let playback else {
                    level = 0
                    return
                }
                playback.setLevelMetering(true)
                defer { playback.setLevelMetering(false) }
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
                    guard value != level else { continue }
                    withAnimation(.linear(duration: Self.tick)) { level = value }
                }
            }
    }
}
