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

    // MARK: - Titles that look like markup

    /// The stress-test feed from #232.
    @Test func aTitleWithAStrayAmpersandAndAnUnclosedTagIsRead() throws {
        let items = (0..<5).map { item($0, title: "Q&A \($0)") }.joined()
        let parsed = try parse("<rss version=\"2.0\"><channel><title>Tom & Jerry <Show></title>\(items)</channel></rss>")
        #expect(!parsed.isPartial)
        #expect(parsed.podcast.title == "Tom & Jerry <Show>")
        #expect(parsed.episodes.map(\.title) == (0..<5).map { "Q&A \($0)" })
    }

    @Test(arguments: ["I <3 radio", "1 < 2", "<Live> tonight", "Ends with <", "שיחה <חי>"])
    func anEpisodeTitleThatLooksLikeMarkupIsRead(_ title: String) throws {
        let parsed = try parse("""
            <rss version="2.0"><channel><title>Show</title>\(item(1, title: title))\(item(2))</channel></rss>
            """)
        #expect(!parsed.isPartial)
        #expect(parsed.episodes.map(\.title) == [title, "Episode 2"])
    }

    @Test func anITunesTitleThatLooksLikeMarkupIsRead() throws {
        let parsed = try parse("""
            <rss version="2.0"><channel><title>Show</title><item><title>A <Live></title>
            <itunes:title>A <Live></itunes:title><guid>g1</guid></item>\(item(2))</channel></rss>
            """)
        #expect(!parsed.isPartial)
        #expect(parsed.episodes.map(\.title) == ["A <Live>", "Episode 2"])
    }

    /// Repairing this would read episodes 2 and 3 as one.
    @Test func aTitleThatIsNeverClosedIsNotRepaired() throws {
        let parsed = try parse("""
            <rss version="2.0"><channel><title>Show</title>\(item(1))
            <item><title>Episode 2<guid>g2</guid></item>\(item(3))</channel></rss>
            """)
        #expect(parsed.isPartial)
        #expect(parsed.episodes.map(\.title) == ["Episode 1"])
    }

    /// Anything that could be real markup, or another part of the feed, is left for the parser to judge.
    @Test(arguments: [
        "<title>Plain &lt;b></title>", "<title>A <b>bold <i>one</i></b><br/></title>", "<title>A <b>x</b> <Live></title>",
        "<title><_b>k</_b> One</title>", "<title><a title=\"x/>y\">k</a> One</title>", "<title>Pre<?x y?>One</title>",
        "<title><![CDATA[<Show>]]> <Live></title>", "<title>One <Live> <!-- x</title>", "<title>Never closed <b>",
        "<title>One<guid>g1</guid><link>x</title>", "<title>One<enclosure url=\"x\"></title>", "<title>One<item><title>Two</title>",
        "<title>One<published>2024-01-01</title>", "<title>Pre<br class = \"x>y\"/>One</title>", "<title>A <Live></title >",
        "<title/><Live></title>", "<itunes:title /><Live></itunes:title>", "<description><p>One</description>", "<!-- <title><Show></title> -->",
        "<description><![CDATA[<title><Show></title>]]></description>",
    ])
    func otherMarkupIsNotRepaired(_ xml: String) {
        #expect(TitleMarkup.escaped(in: Data(xml.utf8)) == nil)
    }

    @Test func onlyTheTitleWithTheUnclosedTagIsRepaired() throws {
        let xml = "<title>A <b>x</b></title><title type=\"text\"\n>Top <items></title><p><title/>"
        let repaired = try #require(TitleMarkup.escaped(in: Data(xml.utf8)))
        #expect(String(decoding: repaired, as: UTF8.self) == xml.replacingOccurrences(of: "<items>", with: "&lt;items>"))
    }

    /// The first tag has no `>` of its own, so the title after it isn't its text.
    @Test func anUnfinishedTitleTagBeforeATitleIsSkipped() throws {
        let xml = "<rss version=\"2.0\"><channel><title <title>Show <Live></title></channel></rss>"
        let repaired = try #require(TitleMarkup.escaped(in: Data(xml.utf8)))
        #expect(String(decoding: repaired, as: UTF8.self) == xml.replacingOccurrences(of: "<Live>", with: "&lt;Live>"))
        #expect(throws: FeedError.self) { _ = try parse(xml) }
    }

    @Test(.timeLimit(.minutes(1))) func manyUnfinishedTitleTagsAreReadOnce() {
        let xml = String(repeating: "<title ", count: 300_000)
        #expect(TitleMarkup.escaped(in: Data(xml.utf8)) == nil)
    }

    /// The parser keeps only the text after a nested tag. Whatever else is wrong with the feed, the
    /// repair mustn't change that title.
    @Test(arguments: [
        ("", ["one", "Episode 2", "Episode 3"], false),
        ("<item><title>Broken</title><description><p>x</description></item>", ["one", "Episode 2"], true),
        ("<item><title>A <Live></title><guid>g9</guid></item>", ["one", "Episode 2", "A <Live>", "Episode 3"], false),
        ("<item><title>A <Live></title><guid>g9</guid></item><item><title>Broken</title><description><p>x</description></item>",
         ["one", "Episode 2", "A <Live>"], true),
    ])
    func aCompleteTitleWithMarkupIsNotChangedByAnErrorElsewhere(_ broken: String, titles: [String], isPartial: Bool) throws {
        let parsed = try parse("""
            <rss version="2.0"><channel><title>Show</title>\(item(1, title: "A <b>bold</b> one"))\(item(2))
            \(broken)\(item(3))</channel></rss>
            """)
        #expect(parsed.isPartial == isPartial)
        #expect(parsed.episodes.map(\.title) == titles)
    }

    @Test func aTitleThatSwallowedItsEpisodesFieldsIsNotRepaired() {
        #expect(throws: FeedError.self) {
            _ = try parse("""
                <rss version="2.0"><channel><title>Show</title><item><title>One<guid>g1</guid>
                <enclosure url="https://example.com/1.mp3"><link>x</link></title></item>\(item(2))</channel></rss>
                """)
        }
    }

    @Test func aCutOffFeedWithAnUnclosedTagInATitleKeepsItsCompleteEpisodes() throws {
        let items = (1...20).map { item($0, title: [4: "A <b>bold</b> one", 5: "<Live> 5"][$0]) }.joined()
        let whole = "<rss version=\"2.0\"><channel><title>Show</title>\(items)</channel></rss>"
        let parsed = try parse(String(whole.dropLast(300)))
        #expect(parsed.isPartial)
        #expect((15..<20).contains(parsed.episodes.count))
        #expect(parsed.episodes.prefix(5).map(\.title) == ["Episode 1", "Episode 2", "Episode 3", "one", "<Live> 5"])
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
