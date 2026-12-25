import SwiftUI

/// Shows how following a show from a link is going: a small spinner when it is slow, a toast when it worked, an alert
/// when it didn't.
struct LinkFollowStatus: ViewModifier {
    /// While something covers the shell, the outcome waits, so it isn't shown where no one can see it.
    let isCovered: Bool
    /// Space from the bottom edge, the same as the toast's.
    let bottomInset: CGFloat
    @Bindable private var follower = LinkFollower.shared

    init(isCovered: Bool, bottomInset: CGFloat) {
        self.isCovered = isCovered
        self.bottomInset = bottomInset
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if follower.isSlow {
                    HStack(spacing: JimmyDesign.Spacing.sm) {
                        ProgressView()
                        Text("Following show…")
                            .font(.jimmy(.subheadline, weight: .medium))
                    }
                    .padding(.horizontal, JimmyDesign.Spacing.lg)
                    .padding(.vertical, JimmyDesign.Spacing.sm + 2)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, bottomInset)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .combine)
                }
            }
            .animation(.easeOut(duration: ToastTiming.appear), value: follower.isSlow)
            .onChange(of: isCovered ? nil : follower.outcome, initial: true) { _, outcome in
                switch outcome {
                case .followed(let title): announce(String(localized: "Following \(title)"))
                case .alreadyFollowing(let title): announce(String(localized: "Already following \(title)"))
                case .failed, nil: break
                }
            }
            .subscriptionErrorAlert(
                error: Binding(get: { failure?.error }, set: { if $0 == nil { follower.outcome = nil } }),
                podcastTitle: failure?.feedURL?.host() ?? "",
                onRetry: { [feedURL = failure?.feedURL] in Task { await follower.follow(feedURL) } }
            )
    }

    private var failure: (error: SubscriptionError, feedURL: URL?)? {
        guard !isCovered, case .failed(let error, let feedURL) = follower.outcome else { return nil }
        return (error, feedURL)
    }

    private func announce(_ message: String) {
        ToastCenter.shared.show(message)
        follower.outcome = nil
    }
}
