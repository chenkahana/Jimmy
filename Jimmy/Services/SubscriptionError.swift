import Foundation

/// Errors from a subscribe/unsubscribe attempt, surfaced by `AppModel.subscribe(feedURL:)` and
/// mapped here for the screens (Discover, Search, podcast detail) that show them. Factored out of
/// the old `SubscriptionStateManager`, which is gone, but
/// these types are still what every subscribe UI shows on failure.
enum SubscriptionError: Error, LocalizedError, Equatable {
    case networkError(String)
    case databaseError(String)
    case alreadySubscribed
    case notSubscribed
    case notFound
    case timeout
    /// A link to follow a show that has no web address in it.
    case invalidLink
    case unknownError(String)

    var errorDescription: String? {
        switch self {
        case .networkError:
            return String(localized: "Network error. Please check your connection and try again.")
        case .databaseError:
            return String(localized: "Unable to save subscription. Please try again.")
        case .alreadySubscribed:
            return String(localized: "You're already subscribed to this podcast.")
        case .notSubscribed:
            return String(localized: "You're not subscribed to this podcast.")
        case .notFound:
            return String(localized: "Podcast not found. Please try again.")
        case .timeout:
            return String(localized: "Operation timed out. Please try again.")
        case .invalidLink:
            return String(localized: "This link doesn't have a podcast address in it.")
        case .unknownError(let message):
            return String(localized: "An error occurred: \(message)")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .networkError:
            return String(localized: "Check your internet connection and try again.")
        case .databaseError:
            return String(localized: "Try restarting the app or contact support if the problem persists.")
        case .alreadySubscribed:
            return String(localized: "You can find this podcast in your library.")
        case .notSubscribed:
            return String(localized: "Subscribe to this podcast first.")
        case .notFound:
            return String(localized: "Make sure the podcast URL is correct.")
        case .timeout:
            return String(localized: "Try again with a better internet connection.")
        case .invalidLink:
            return nil
        case .unknownError:
            return String(localized: "Try again or contact support if the problem persists.")
        }
    }

    /// Maps whatever `AppModel.subscribe(feedURL:)` threw (or any other error) to one of these
    /// cases, the way `SubscriptionStateManager.mapError` used to.
    static func mapping(_ error: Error) -> SubscriptionError {
        if let subscriptionError = error as? SubscriptionError {
            return subscriptionError
        }
        // An error with its own text already says what went wrong; don't guess from the words in it.
        if let description = (error as? LocalizedError)?.errorDescription {
            return .unknownError(description)
        }
        if error.localizedDescription.contains("network") || error.localizedDescription.contains("internet") {
            return .networkError(error.localizedDescription)
        }
        if error.localizedDescription.contains("database") || error.localizedDescription.contains("save") {
            return .databaseError(error.localizedDescription)
        }
        if error.localizedDescription.contains("timeout") {
            return .timeout
        }
        if error.localizedDescription.contains("not found") {
            return .notFound
        }
        return .unknownError(error.localizedDescription)
    }
}

struct SubscriptionErrorHandler {
    static func handle(_ error: SubscriptionError, for podcastTitle: String) -> String {
        switch error {
        case .networkError:
            return String(localized: "Network error while subscribing to \(podcastTitle). Please check your connection and try again.")
        case .databaseError:
            return String(localized: "Unable to save subscription to \(podcastTitle). Please try again.")
        case .alreadySubscribed:
            return String(localized: "You're already subscribed to \(podcastTitle).")
        case .notSubscribed:
            return String(localized: "You're not subscribed to \(podcastTitle).")
        case .notFound:
            return String(localized: "\(podcastTitle) not found. Please try again.")
        case .timeout:
            return String(localized: "Subscription to \(podcastTitle) timed out. Please try again.")
        case .invalidLink:
            return String(localized: "This link doesn't have a podcast address in it.")
        case .unknownError(let message):
            return String(localized: "Failed to subscribe to \(podcastTitle): \(message)")
        }
    }

}
