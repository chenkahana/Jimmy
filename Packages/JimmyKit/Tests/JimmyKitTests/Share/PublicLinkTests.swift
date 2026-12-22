import Foundation
import Testing
@testable import JimmyKit

struct PublicLinkTests {
    @Test(arguments: [
        "https://feeds.example.com/show.xml",
        "http://example.com/feed?id=42",
        "https://example.com/feed?format=rss&category=news"
    ])
    func sharesPublicAddresses(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(PublicLink.shareable(url) == url)
    }

    @Test(arguments: [
        "https://user:pass@example.com/feed.xml",
        "https://user@example.com/feed.xml",
        "https://example.com/feed.xml?token=abc",
        "https://example.com/feed.xml?access_token=abc",
        "https://example.com/feed.xml?AUTH=abc",
        "https://example.com/feed.xml?apikey=abc",
        "https://example.com/feed.xml?X-Amz-Signature=abc",
        "https://example.com/feed.xml?u=8f14e45fceea167a5a36dedd4bea2543",
        "https://example.com/private/8f14e45f/feed.xml",
        "https://www.patreon.com/rss/show?show=1",
        "https://example.supportingcast.fm/content/abc.rss",
        "https://localhost/feed.xml",
        "https://studio.local/feed.xml",
        "https://192.168.1.4/feed.xml",
        "file:///var/mobile/episode.mp3",
        "jimmy-local://imported-audio"
    ])
    func refusesPersonalAndLocalAddresses(_ string: String) throws {
        #expect(PublicLink.shareable(try #require(URL(string: string))) == nil)
    }

    @Test func aPageIsNeverTheAudio() throws {
        let audio = try #require(URL(string: "https://example.com/play/1"))
        #expect(PublicLink.page(audio, audioURL: audio) == nil)
        #expect(PublicLink.page(URL(string: "https://example.com/one.MP3")) == nil)
        #expect(PublicLink.page(URL(string: "https://example.com/one")) != nil)
    }

    @Test func spotifyLinksKeepTheirKindAndLoseTracking() throws {
        let id = "2MAi0BvDc6GTFvKFPXnkCL"
        let show = try #require(URL(string: "https://open.spotify.com/intl-de/show/\(id)?si=abc"))
        #expect(SpotifyLink.url(show, kind: .show)?.absoluteString == "https://open.spotify.com/show/\(id)")
        #expect(SpotifyLink.url(show, kind: .episode) == nil)
        #expect(SpotifyLink.url(URL(string: "https://open.spotify.com/search/daily"), kind: .show) == nil)
        #expect(SpotifyLink.url(URL(string: "https://open.spotify.com.example.com/show/\(id)"), kind: .show) == nil)
    }

    @Test func thePreferredSourceIsRSSUntilOneIsChosen() throws {
        let name = "share-source-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ShareSource.stored(in: defaults) == .rss)
        defaults.set(ShareSource.applePodcasts.rawValue, forKey: ShareSource.defaultsKey)
        #expect(ShareSource.stored(in: try #require(UserDefaults(suiteName: name))) == .applePodcasts)
        defaults.set("gone", forKey: ShareSource.defaultsKey)
        #expect(ShareSource.stored(in: defaults) == .rss)
    }
}
