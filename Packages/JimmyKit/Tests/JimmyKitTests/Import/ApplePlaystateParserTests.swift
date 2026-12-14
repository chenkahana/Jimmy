import Foundation
import Testing
@testable import JimmyKit

struct ApplePlaystateParserTests {
    private func fixture() throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Import/
            .deletingLastPathComponent() // JimmyKitTests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // JimmyKit/
            .deletingLastPathComponent() // Packages/
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Tests/Fixtures/AppleHistory/Podcasts Playstate.csv")
        return try Data(contentsOf: url)
    }

    private func date(_ text: String) -> Date? {
        ApplePlaystateParser.date(text)
    }

    @Test func recognizesThePlaystateHeader() throws {
        #expect(ApplePlaystateParser.recognizes(try fixture()))
        #expect(!ApplePlaystateParser.recognizes(Data("Title,Feed\nA,https://x.com\n".utf8)))
    }

    /// Untouched episodes carry no history and are left out; an unreadable row is reported.
    @Test func keepsOnlyEpisodesWithHistory() throws {
        let result = try ApplePlaystateParser.parse(data: try fixture())
        #expect(result.history.map(\.guid) == [
            "47d0cf4b413af5ed37afcd188e5074e6", "synapse-0042", "synapse-0041", "tag:example.com:7-12",
        ])
        #expect(result.skipped.count == 1)
        #expect(result.feeds.isEmpty)
        #expect(result.showNames.isEmpty)
    }

    /// A position means still in progress; a play with no position means played through.
    @Test func readsPlayedStateAndPosition() throws {
        let history = try ApplePlaystateParser.parse(data: try fixture()).history
        let byGUID = Dictionary(uniqueKeysWithValues: history.map { ($0.guid ?? "", $0) })

        let finished = try #require(byGUID["47d0cf4b413af5ed37afcd188e5074e6"])
        #expect(finished.isPlayed)
        #expect(finished.position == nil)
        #expect(finished.feedURL?.absoluteString == "http://adversariallearning.libsyn.com/rss")
        #expect(finished.updatedAt == date("2017-06-07T01:06:29.252Z"))

        let partway = try #require(byGUID["synapse-0042"])
        #expect(!partway.isPlayed)
        #expect(partway.position == 1296.5)
        #expect(partway.updatedAt == date("2026-04-29T22:01:00.118Z"))

        let marked = try #require(byGUID["synapse-0041"])
        #expect(marked.isPlayed)
        #expect(marked.updatedAt == date("2026-04-20T08:00:00.000Z"))
    }

    @Test func readsQuotedFieldsWithCommas() throws {
        let history = try ApplePlaystateParser.parse(data: try fixture()).history
        let quoted = try #require(history.first { $0.guid == "tag:example.com:7-12" })
        #expect(quoted.feedURL?.absoluteString == "https://feeds.example.com/q.php?show=7,b")
        #expect(quoted.isPlayed)
        #expect(quoted.updatedAt == date("2026-03-01T10:00:00Z"))
    }

    /// Apple has written `Manually set` both with and without the question mark; columns are found by name.
    @Test func findsColumnsByNameInAnyOrder() throws {
        let csv = "\u{FEFF}Has Been Played?,Playback Position,Episode ID,Feed URL\nYes,,g-1,https://a.example.com/rss\n"
        let history = try ApplePlaystateParser.parse(data: Data(csv.utf8)).history
        #expect(history.map(\.guid) == ["g-1"])
        #expect(history.first?.isPlayed == true)
    }

    @Test func ignoresPositionsThatAreNotRealPositions() throws {
        let csv = "Feed URL,Episode ID,Playback position,Play count,Has been played?\n"
            + "https://a.example.com/rss,inf,1e309,1,Yes\n"
            + "https://a.example.com/rss,nan,nan,,\n"
            + "https://a.example.com/rss,huge,1e100,1,Yes\n"
            + "https://a.example.com/rss,below,-30,,\n"
            + "https://a.example.com/rss,real,1296.5,1,Yes\n"
        let history = try ApplePlaystateParser.parse(data: Data(csv.utf8)).history
        #expect(history.map(\.guid) == ["inf", "huge", "real"])
        #expect(history.map(\.position) == [nil, nil, 1296.5])
        #expect(history.map(\.isPlayed) == [true, true, false])
    }

    @Test func rejectsAFileWithoutTheColumns() {
        #expect(throws: ImportError.malformed) {
            try ApplePlaystateParser.parse(data: Data("Name,Date\nA,B\n".utf8))
        }
    }

    @Test func csvKeepsLineBreaksAndQuotesInsideQuotedFields() {
        let rows = CSV.rows("a,\"b \"\"c\"\"\nd\",e\r\n\r\nf,g")
        #expect(rows == [["a", "b \"c\"\nd", "e"], ["f", "g"]])
    }
}
