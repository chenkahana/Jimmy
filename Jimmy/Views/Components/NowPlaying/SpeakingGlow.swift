//
//  SpeakingGlow.swift
//  Jimmy
//

import SwiftUI
import JimmyKit

/// Feed the light from the existing envelope without animating the cover or its text.
struct SpeakingArtwork: ViewModifier {
    let playback: Playback?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var level = 0.0

    private static let tick: TimeInterval = 1.0 / 60
    /// How often to look again while paused, to notice playback starting.
    private static let idleTick: TimeInterval = 0.25

    private var meters: Bool {
        playback != nil && !reduceMotion && !reduceTransparency && scenePhase == .active
    }

    func body(content: Content) -> some View {
        content
            .environment(\.speakingLevel, level)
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
            .offset(x: 9 * level, y: -12 * level)
            .opacity(JimmyDesign.ArtworkGlow.opacity + JimmyDesign.ArtworkGlow.speakingOpacity * level)
    }
}

extension EnvironmentValues {
    /// How loud the playing episode is right now, 0...1, as `SpeakingArtwork` meters it. 0 outside it.
    @Entry var speakingLevel: Double = 0
}

nonisolated struct PlayerCoverShape: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.18, style: .continuous).path(in: rect)
    }
}

struct PlayerCoverLight: ViewModifier {
    let expanded: Bool
    let playing: Bool
    var shadowTint: Color? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.speakingLevel) private var level
    @State private var arrived = false

    func body(content: Content) -> some View {
        let raised = expanded && (arrived || reduceMotion)
        let lift: CGFloat = raised ? (playing ? 1 : 0.55) : 0
        let light = reduceMotion ? 0 : level
        return content
            .overlay {
                if !reduceTransparency {
                    let edge = LinearGradient(
                        colors: [.white.opacity(0.16), .white.opacity(0.65), .white.opacity(0.04),
                                 .black.opacity(0.16), .white.opacity(0.26)],
                        startPoint: UnitPoint(x: -0.35 + 0.6 * lift, y: 0),
                        endPoint: UnitPoint(x: 0.65 + 0.6 * lift, y: 1)
                    )
                    PlayerCoverShape()
                        .stroke(edge, lineWidth: expanded ? 1.3 : 0.75)
                        .opacity(0.74 + 0.26 * light)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .shadow(color: JimmyDesign.Shadow.tinted(by: shadowTint, opacity: 0.24),
                    radius: 2 + 15 * lift, y: 1 + 12 * lift)
            .rotation3DEffect(.degrees(expanded && !raised ? 7 : 0), axis: (x: 1, y: -0.4, z: 0))
            .onAppear {
                guard expanded, !arrived else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.62)) {
                    arrived = true
                }
            }
    }
}
