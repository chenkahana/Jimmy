import XCTest

@MainActor
final class ConanLibraryProofTests: XCTestCase {
    private let showID = "2C2D9D2C-190D-3753-D3CD-639F0313E2BA"
    private let originalIDs = ["D651AD13-79F9-D4D8-2D1A-4AFAE725E904", "31FCE997-ABD2-1588-D2DC-26239A4C38A3"]
    private let alternateIDs = ["C5F2E5E1-0DC1-D4F5-AE69-5E92516C3DE7", "1F35F3AA-4193-E139-C359-9C45CF0E6D41"]
    private let titles = ["Conan and the Quazys", "Eric Idle (2026)"]

    func testLibraryShowNativeEpisodeRowsAfterRefreshAndRelaunch() throws {
        continueAfterFailure = false
        let fixture = try fixtureData()
        let exactMode = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "conan-proof-mode", withExtension: "txt"))
        let mode = try String(contentsOf: exactMode, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(["baseline", "v2"].contains(mode))
        let runID = UUID().uuidString
        let app = XCUIApplication()
        var receipts = [String]()
        for phase in ["seed", "refresh", "reopen"] {
            app.launchArguments = ["-conanLibraryProof", "-selectedTab", "queue", "-libraryViewMode", "Shows",
                                   "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launchEnvironment = ["JIMMY_CONAN_PROOF_ID": runID,
                                     "JIMMY_CONAN_PROOF_PHASE": phase,
                                     "JIMMY_CONAN_PROOF_PLAIN": fixture.unwrapped,
                                     "JIMMY_CONAN_PROOF_WRAPPED": fixture.wrapped]
            app.launch()
            XCTAssertTrue(app.staticTexts["conan.proof.ready.\(phase)"].waitForExistence(timeout: 20), "Fixture phase must be complete before asserting UI")
            let library = app.buttons["Library"].firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 10))
            library.tap()
            let show = app.descendants(matching: .any)["library-show-\(showID)"].firstMatch
            XCTAssertTrue(show.waitForExistence(timeout: 10), "Open the show from the Library grid, not Search or a deep link")
            show.tap()
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 10), "Native PodcastPage List must exist")
            XCTAssertTrue(app.buttons["Filter and Sort"].waitForExistence(timeout: 10))
            var seen = Set<String>()
            var seenTitles = [String: String]()
            let expectDuplicates = mode == "baseline" && phase != "seed"
            let ids = expectDuplicates ? originalIDs + alternateIDs : originalIDs
            let expectedTitles = expectDuplicates ? titles + titles : titles
            let expectedIDs = Set(ids.map { "episode.row.\($0)" })
            for scan in 0..<5 {
                for row in list.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "episode.row.")).allElementsBoundByIndex where row.exists {
                    seen.insert(row.identifier)
                    seenTitles[row.identifier] = row.label
                }
                if scan < 4 { list.swipeUp(velocity: .slow) }
            }
            let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            capture.name = "Conan iPhone Library Episodes \(mode) \(phase)"
            capture.lifetime = .keepAlways
            add(capture)
            XCTAssertEqual(seen, expectedIDs, "Exact visible row IDs in \(phase); aliases are not hidden by title")
            XCTAssertTrue(app.staticTexts["conan.proof.rows.\(ids.count)"].exists, "Same native app persisted the expected row count")
            for (id, title) in zip(ids, expectedTitles) {
                XCTAssertTrue(seenTitles["episode.row.\(id)"]?.hasPrefix(title) == true)
            }
            receipts.append("CONAN_NATIVE mode=\(mode) phase=\(phase) rows=\(ids.count) queue-and-progress=preserved")
            app.terminate()
        }
        let receipt = XCTAttachment(data: Data((receipts.joined(separator: "\n") + "\n").utf8),
                                    uniformTypeIdentifier: "public.plain-text")
        receipt.name = "conan-native-receipt.txt"
        receipt.lifetime = .keepAlways
        add(receipt)
    }

    private func fixtureData() throws -> (unwrapped: String, wrapped: String) {
        let bundle = Bundle(for: type(of: self))
        let unwrapped = try XCTUnwrap(bundle.url(forResource: "conan_enclosure_unwrapped", withExtension: "xml"))
        let wrapped = try XCTUnwrap(bundle.url(forResource: "conan_enclosure_wrapped", withExtension: "xml"))
        return (try Data(contentsOf: unwrapped).base64EncodedString(), try Data(contentsOf: wrapped).base64EncodedString())
    }
}
