import SwiftUI

/// Perceived-speed rule 18 (chenkahana/design, craft-rules.md): skip the spinner on a fast load.
nonisolated enum SpinnerDelay {
    /// How long a load must run before a spinner appears. Under this, the screen stays quiet.
    nonisolated static let seconds: Double = 0.25
}

/// A spinner that only shows if the work is still going after `SpinnerDelay.seconds`.
/// A load that finishes sooner never flashes one.
struct DelayedProgressView: View {
    var delay: Double = SpinnerDelay.seconds
    @State private var isVisible = false

    var body: some View {
        ProgressView()
            .opacity(isVisible ? 1 : 0)
            .task {
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled {
                    withAnimation(.easeOut(duration: 0.15)) { isVisible = true }
                }
            }
    }
}
