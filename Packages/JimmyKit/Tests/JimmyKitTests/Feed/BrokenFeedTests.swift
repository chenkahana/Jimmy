import Foundation
import Testing
@testable import JimmyKit

/// Documents that aren't feeds, and feeds that aren't well-formed XML.
struct BrokenFeedTests {
    private func parse(_ xml: String) throws -> ParsedFeed {
        try FeedParser.parse(data: Data(xml.utf8), podcastID: FeedFixtures.samplePodcastID, feedURL: FeedFixtures.sampleFeedURL)
    }

    private func item(_ number: Int, title: String? = nil, audio: String? = nil) -> String {
        """
        <item><title>\(title ?? "Episode \(number)")</title><guid>g\(number)</guid>
        <enclosure url="\(audio ?? "https://example.com/\(number).mp3")" type="audio/mpeg"/></item>
        """
    }

    // MARK: - Not a feed

    @Test(arguments: [
        "<!DOCTYPE html><html><head><title>Home</title></head><body><p>Hello</p></body></html>",
        "<html><head><meta charset=\"utf-8\"><title>Unclosed</title><body>Tom & Jerry",
        "<opml version=\"2.0\"><body/></opml>",
        "{\"error\": \"not found\"}",
        "",
    ])
    func documentsThatAreNotFeedsAreRejected(_ document: String) {
        #expect(throws: FeedError.notAFeed) { _ = try parse(document) }
    }

    @Test func theErrorsHaveReadableMessages() {
        let errors: [any Error] = [
            FeedError.notAFeed, FeedError.malformed(reason: "x"), FeedFetchError.insecureAddress,
            FeedFetchError.http(statusCode: 404), FeedFetchError.invalidResponse,
        ]
        for error in errors {
            #expect((error as? LocalizedError)?.errorDescription?.isEmpty == false)
            #expect(!error.localizedDescription.contains("JimmyKit"))
        }
    }

    @Test func rdfFeedsAreAccepted() throws {
        let parsed = try parse("""
            <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/">
            <channel><title>Old format</title></channel>\(item(1))</rdf:RDF>
            """)
        #expect(parsed.podcast.title == "Old format")
        #expect(parsed.episodes.count == 1)
    }

    // MARK: - Stray ampersands

    @Test func strayAmpersandsAreRepairedInTextAndAddresses() throws {
        let parsed = try parse("""
            <rss version="2.0"><channel><title>Tom & Jerry</title>
            \(item(1, title: "Q&A; R&B &amp; more &#8211; &#x2014; &nbsp;x", audio: "https://example.com/1.mp3?a=1&b=2"))
            <item><title><![CDATA[Salt & Pepper]]></title><guid>g2</guid><!-- a & b --></item>
            </channel></rss>
            """)
        #expect(!parsed.isPartial)
        #expect(parsed.podcast.title == "Tom & Jerry")
        #expect(parsed.episodes.map(\.title) == ["Q&A; R&B & more \u{2013} \u{2014} &nbsp;x", "Salt & Pepper"])
        #expect(parsed.episodes.first?.audioURL?.absoluteString == "https://example.com/1.mp3?a=1&b=2")
    }

    @Test func repairLeavesValidDocumentsAndDeclaredEntitiesAlone() {
        func escaped(_ xml: String) -> String? {
            StrayAmpersands.escaped(in: Data(xml.utf8)).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(escaped("<a>1 &lt; 2 &amp;&#38;&#x26;</a><![CDATA[&]]><!-- & --><?p &?>") == nil)
        #expect(escaped("<!DOCTYPE rss [<!ENTITY co \"Co\">]><a>&co; & &</a>")
            == "<!DOCTYPE rss [<!ENTITY co \"Co\">]><a>&co; &amp; &amp;</a>")
        #expect(escaped("<a>&#; &#xZZ; &") == "<a>&amp;#; &amp;#xZZ; &amp;")
    }

    // MARK: - Cut-off feeds

    @Test func aCutOffFeedKeepsItsCompleteEpisodes() throws {
        let items = (1...50).map { item($0) }.joined()
        let whole = "<rss version=\"2.0\"><channel><title>Long show</title>\(items)</channel></rss>"
        let parsed = try parse(String(whole.dropLast(700)))
        #expect(parsed.isPartial)
        #expect((40..<50).contains(parsed.episodes.count))
        #expect(parsed.episodes.allSatisfy { $0.audioURL != nil })
        #expect(parsed.podcast.title == "Long show")
    }

    @Test func aCutOffFeedWithoutACompleteEpisodeFails() {
        #expect {
            _ = try parse("<rss version=\"2.0\"><channel><title>Show</title><item><title>Epis")
        } throws: { error in
            if case FeedError.malformed = error { return true }
            return false
        }
    }

    // MARK: - Addresses and dates

    @Test func artworkIsReadOverHTTPSAndTheNewAddressIsTrimmed() throws {
        let parsed = try parse("""
            <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Show</title>
            <itunes:image href="http://example.com/cover.jpg"/>
            <itunes:new-feed-url>
              https://new.example.com/feed
            </itunes:new-feed-url>
            <item><title>One</title><itunes:image href="http://example.com:8080/one.jpg"/></item>
            </channel></rss>
            """)
        #expect(parsed.podcast.artworkURL?.absoluteString == "https://example.com/cover.jpg")
        #expect(parsed.episodes.first?.artworkURL?.absoluteString == "http://example.com:8080/one.jpg")
        #expect(parsed.podcast.newFeedURL?.absoluteString == "https://new.example.com/feed")
    }

    @Test func theLatestEpisodeDateIgnoresDatesMoreThanADayAhead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func latest(_ offsets: [TimeInterval]) -> Date? {
            ParsedFeed(podcast: .init(), episodes: offsets.map { Episode(title: "E", publishedDate: now.addingTimeInterval($0)) })
                .latestEpisodeDate(now: now)
        }
        #expect(latest([-500, 86_401, 2e9]) == now.addingTimeInterval(-500))
        #expect(latest([-500, 3_600]) == now.addingTimeInterval(3_600))
        #expect(latest([2e9]) == nil)
    }
}
