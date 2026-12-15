import SwiftUI

/// How long a toast takes: a blink in, two seconds on screen, a slower fade out (docs/motion-timing.md in the
/// design repo: out is slower than in, so it does not vanish the moment you notice it).
enum ToastTiming {
    static let appear: Double = 0.14
    static let hold: Double = 2.0
    static let disappear: Double = 0.35

    static var appearAnimation: Animation { .easeOut(duration: appear) }
    static var disappearAnimation: Animation { .easeIn(duration: disappear) }
}

/// A quiet "done" message that never stops anyone: a glass capsule at the bottom, VoiceOver announces it.
///
///     ToastCenter.shared.show("Link copied")
///
/// Success only. A decision or an error that loses something still belongs in an alert. `toastHost()` on the app's
/// root draws it, so it also works right after a sheet closes.
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()

    private(set) var message: String?
    private var hideTask: Task<Void, Never>?

    private init() {}

    func show(_ message: String) {
        hideTask?.cancel()
        AccessibilityService.shared.announce(message)
        withAnimation(ToastTiming.appearAnimation) { self.message = message }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ToastTiming.hold))
            guard !Task.isCancelled else { return }
            withAnimation(ToastTiming.disappearAnimation) { self?.message = nil }
        }
    }
}

private struct ToastCapsule: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.jimmy(.subheadline, weight: .medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, JimmyDesign.Spacing.lg)
            .padding(.vertical, JimmyDesign.Spacing.sm + 2)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, JimmyDesign.Spacing.lg)
    }
}

private struct ToastHost: ViewModifier {
    /// Space from the bottom edge, clear of the tab bar and the mini player above it.
    let bottomInset: CGFloat
    private let center = ToastCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message = center.message {
                ToastCapsule(message: message)
                    .padding(.bottom, bottomInset)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                    // Announced when it shows, so the visual copy is not a second stop.
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Draws `ToastCenter` messages over this view. Put it once, on the app's root.
    func toastHost(bottomInset: CGFloat = 96) -> some View {
        modifier(ToastHost(bottomInset: bottomInset))
    }
}
