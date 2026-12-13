import SwiftUI
import UIKit

// MARK: - Motion Compatibility Layer
// Provides Motion-like APIs using native SwiftUI and UIKit

/// Motion haptic feedback utilities
enum Motion {
    static func lightHaptic() {
        let impactFeedback = UIImpactFeedbackGenerator(style: .light)
        impactFeedback.impactOccurred()
    }
    
    static func mediumHaptic() {
        let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
        impactFeedback.impactOccurred()
    }
    
    static func rigidHaptic() {
        let impactFeedback = UIImpactFeedbackGenerator(style: .rigid)
        impactFeedback.impactOccurred()
    }
    
    static func selectionHaptic() {
        let selectionFeedback = UISelectionFeedbackGenerator()
        selectionFeedback.selectionChanged()
    }
}

// MARK: - Animation Extensions
// One motion vocabulary (docs/design.md): snappy for panels and state changes, a soft spring for paging.
extension Animation {
    static var motion: Animation { .snappy(duration: 0.3) }
    static var motionGentle: Animation { .snappy(duration: 0.3) }
    static var motionMicro: Animation { .snappy(duration: 0.25) }
    static var motionTransition: Animation { .spring(response: 0.38, dampingFraction: 0.82) }
    /// Soft settle for paging and large surfaces (docs/motion.md: settle spring).
    static var motionSettle: Animation { .spring(response: 0.55, dampingFraction: 0.82) }
}

// MARK: - Reduce Motion gate
// One gate for every non-system animation. System transitions (navigationTransition(.zoom)) already honor Reduce Motion.
extension Motion {
    /// `withAnimation` that does nothing visible when Reduce Motion is on.
    @MainActor
    static func animate<R>(_ animation: Animation? = .motion, _ body: () throws -> R) rethrows -> R {
        try withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : animation, body)
    }
}

private struct MotionGate<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation?
    let value: V

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// `.animation(_:value:)` that is skipped when Reduce Motion is on.
    func motionGated<V: Equatable>(_ animation: Animation? = .motion, value: V) -> some View {
        modifier(MotionGate(animation: animation, value: value))
    }
}
