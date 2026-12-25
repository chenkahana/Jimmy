import Foundation
import JimmyKit
import Observation

/// Follows a show from a `jimmy://subscribe` link and holds the outcome until `LinkFollowStatus` can show it.
@MainActor
@Observable
final class LinkFollower {
    static let shared = LinkFollower()

    enum Outcome: Equatable {
        case followed(title: String)
        case alreadyFollowing(title: String)
        case failed(SubscriptionError, feedURL: URL?)
    }

    var outcome: Outcome?
    /// True once a follow has run for `SpinnerDelay.seconds`.
    private(set) var isSlow = false
    @ObservationIgnored private var inFlight: Set<URL> = []

    /// `feedURL` is nil when the link had no usable address.
    func follow(_ feedURL: URL?) async {
        guard let feedURL else {
            outcome = .failed(.invalidLink, feedURL: nil)
            return
        }
        guard inFlight.insert(feedURL).inserted else { return }
        let slowTimer = Task {
            try await Task.sleep(for: .seconds(SpinnerDelay.seconds))
            // The follow can end while this waits for its turn on the main actor.
            guard inFlight.contains(feedURL) else { return }
            isSlow = true
            AccessibilityService.shared.announce(String(localized: "Following show…"))
        }
        let result = await result(of: feedURL)
        slowTimer.cancel()
        inFlight.remove(feedURL)
        if inFlight.isEmpty { isSlow = false }
        outcome = result
    }

    private func result(of feedURL: URL) async -> Outcome {
        do {
            guard let model = AppModel.current, let store = model.readyStore else { throw AppModelError.storeNotReady }
            let followed = try await store.podcasts()
            let key = FeedURLNormalizer.key(for: feedURL)
            if let podcast = followed.first(where: { FeedURLNormalizer.key(for: $0.feedURL) == key }) {
                return .alreadyFollowing(title: podcast.title)
            }
            let podcast = try await model.subscribe(feedURL: feedURL)
            // The address can belong to a show that is followed under another one.
            return followed.contains { $0.id == podcast.id }
                ? .alreadyFollowing(title: podcast.title)
                : .followed(title: podcast.title)
        } catch {
            return .failed(.mapping(error), feedURL: feedURL)
        }
    }
}
