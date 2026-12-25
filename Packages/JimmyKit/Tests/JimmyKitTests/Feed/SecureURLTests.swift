import Foundation
import Testing
@testable import JimmyKit

struct SecureURLTests {
    @Test(arguments: [
        ("http://example.com/a?b=c#d", "https://example.com/a?b=c#d"),
        ("HTTP://example.com:80/a", "https://example.com/a"),
        ("http://user:pw@example.com/feed", "https://user:pw@example.com/feed"),
        ("http://example.com/a%20b.mp3", "https://example.com/a%20b.mp3"),
        ("http://example.com:8080/a", "http://example.com:8080/a"),
        ("https://example.com/a", "https://example.com/a"),
        ("Imported/file.mp3", "Imported/file.mp3"),
    ])
    func upgradesOnlyPlainHTTPOnItsUsualPort(_ address: String, _ expected: String) {
        #expect(SecureURL.upgraded(URL(string: address)!).absoluteString == expected)
    }

    @Test func httpAndHTTPSAreOneFeed() {
        let keys = ["http://example.com/feed", "https://example.com/feed/", "feed://Example.com/feed"]
            .map { FeedURLNormalizer.key(for: URL(string: $0)!) }
        #expect(Set(keys).count == 1)
    }

    /// The value was computed before http and https shared a key. Stored episodes have such IDs.
    @Test func episodeIDsOfHTTPFeedsDoNotChange() {
        let id = FeedIDs.generateFeedScopedEpisodeID(
            feedURL: URL(string: "http://example.com/feed.xml")!, audioURL: URL(string: "http://example.com/1.mp3"), fallbackID: UUID()
        )
        #expect(id.uuidString == "ECC58B44-60FD-F852-26F5-A50ACD8AE879")
    }
}
