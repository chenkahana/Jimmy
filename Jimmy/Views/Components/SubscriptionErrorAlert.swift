import SwiftUI

extension View {
    /// Presents a subscription error alert with retry functionality
    func subscriptionErrorAlert(
        error: Binding<SubscriptionError?>,
        podcastTitle: String,
        onRetry: @escaping () -> Void
    ) -> some View {
        self.alert(
            "Subscription Error",
            isPresented: Binding(
                get: { error.wrappedValue != nil },
                set: { if !$0 { error.wrappedValue = nil } }
            )
        ) {
            // Dismiss button
            Button("OK", role: .cancel) {
                error.wrappedValue = nil
            }
            
            // Retry button (only for retryable errors)
            if let currentError = error.wrappedValue, isRetryableError(currentError) {
                Button("Try Again") {
                    error.wrappedValue = nil
                    onRetry()
                }
            }
        } message: {
            if let currentError = error.wrappedValue {
                Text(SubscriptionErrorHandler.handle(currentError, for: podcastTitle))
            }
        }
    }
}

// MARK: - Helper Functions

private func isRetryableError(_ error: SubscriptionError) -> Bool {
    switch error {
    case .networkError, .databaseError, .timeout, .unknownError, .notFound:
        return true
    case .alreadySubscribed, .notSubscribed, .invalidLink:
        return false
    }
}
