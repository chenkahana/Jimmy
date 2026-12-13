import XCTest
import UIKit
@testable import Jimmy

@MainActor
final class EpisodeArtworkLoaderTests: XCTestCase {
    private let episodeURL = URL(filePath: "/artwork/episode.jpg")
    private let showURL = URL(filePath: "/artwork/show.jpg")
    private let episodeImage = UIImage()
    private let showImage = UIImage()

    func testCandidatesPutEpisodeArtFirstAndDropDuplicates() {
        XCTAssertEqual(EpisodeArtworkLoader.candidates(episode: episodeURL, show: showURL), [episodeURL, showURL])
        XCTAssertEqual(EpisodeArtworkLoader.candidates(episode: nil, show: showURL), [showURL])
        XCTAssertEqual(EpisodeArtworkLoader.candidates(episode: showURL, show: showURL), [showURL])
        XCTAssertEqual(EpisodeArtworkLoader.candidates(episode: nil, show: nil), [])
    }

    func testEpisodeArtWinsWhenBothLoad() async {
        let fake = FakeImageSource([episodeURL: episodeImage, showURL: showImage])
        let loader = fake.makeLoader()
        await loader.resolve([episodeURL, showURL])
        XCTAssertTrue(loader.image === episodeImage)
    }

    func testShowArtStandsInUntilEpisodeArtArrives() async {
        let fake = FakeImageSource([episodeURL: episodeImage, showURL: showImage], gated: [episodeURL])
        let loader = fake.makeLoader()
        let resolving = Task { await loader.resolve([episodeURL, showURL]) }
        while !fake.isWaiting(on: episodeURL) || loader.image == nil { await Task.yield() }
        XCTAssertTrue(loader.image === showImage)
        fake.release(episodeURL)
        await resolving.value
        XCTAssertTrue(loader.image === episodeImage)
    }

    func testLateShowArtNeverReplacesEpisodeArt() async {
        let fake = FakeImageSource([episodeURL: episodeImage, showURL: showImage], gated: [showURL])
        let loader = fake.makeLoader()
        let resolving = Task { await loader.resolve([episodeURL, showURL]) }
        while !fake.isWaiting(on: showURL) || loader.image == nil { await Task.yield() }
        fake.release(showURL)
        await resolving.value
        XCTAssertTrue(loader.image === episodeImage)
    }

    func testMissingEpisodeArtUsesShowArt() async {
        let fake = FakeImageSource([showURL: showImage])
        let loader = fake.makeLoader()
        await loader.resolve(EpisodeArtworkLoader.candidates(episode: nil, show: showURL))
        XCTAssertTrue(loader.image === showImage)
    }

    func testFailedEpisodeArtFallsBackToShowArt() async {
        // A 404 or an image that won't decode reaches the loader as nil.
        let fake = FakeImageSource([showURL: showImage])
        let loader = fake.makeLoader()
        await loader.resolve([episodeURL, showURL])
        XCTAssertTrue(loader.image === showImage)
        XCTAssertEqual(Set(fake.loads), [episodeURL, showURL])
    }

    func testBothFailingLeavesTheNeutralSlot() async {
        let fake = FakeImageSource([:])
        let loader = fake.makeLoader()
        await loader.resolve([episodeURL, showURL])
        XCTAssertNil(loader.image)
        XCTAssertNil(loader.displayImage(for: [episodeURL, showURL]))
    }

    func testIdenticalURLsLoadOnce() async {
        let fake = FakeImageSource([:])
        let loader = fake.makeLoader()
        await loader.resolve(EpisodeArtworkLoader.candidates(episode: showURL, show: showURL))
        XCTAssertEqual(fake.loads, [showURL])
    }

    func testCachedShowArtShowsAtOnceAndAFailedEpisodeLoadKeepsIt() async {
        let fake = FakeImageSource([showURL: showImage], cached: [showURL: showImage])
        let loader = fake.makeLoader()
        XCTAssertTrue(loader.displayImage(for: [episodeURL, showURL]) === showImage,
                      "offline cache hit on the first frame")
        await loader.resolve([episodeURL, showURL])
        XCTAssertTrue(loader.image === showImage)
    }

    func testFailedCandidateIsNotRetriedWhenTheRowReappears() async {
        let fake = FakeImageSource([showURL: showImage])
        let loader = fake.makeLoader()
        await loader.resolve([episodeURL, showURL])
        await loader.resolve([episodeURL, showURL])
        XCTAssertEqual(fake.loads.filter { $0 == episodeURL }.count, 1)
        XCTAssertEqual(fake.loads.filter { $0 == showURL }.count, 1, "the shown cover is kept, not reloaded")
    }

    func testReappearingRowKeepsItsEpisodeArt() async {
        let fake = FakeImageSource([episodeURL: episodeImage, showURL: showImage], cached: [showURL: showImage])
        let loader = fake.makeLoader()
        await loader.resolve([episodeURL, showURL])
        XCTAssertTrue(loader.image === episodeImage)
        let loadsBefore = fake.loads.count
        await loader.resolve([episodeURL, showURL])
        XCTAssertTrue(loader.image === episodeImage, "never drops back to the show's cover")
        XCTAssertEqual(fake.loads.count, loadsBefore, "nothing ranked below the shown image is reloaded")
    }

    func testLateResultForAReusedRowIsDropped() async {
        let otherURL = URL(filePath: "/artwork/other.jpg")
        let otherImage = UIImage()
        let fake = FakeImageSource([episodeURL: episodeImage, otherURL: otherImage], gated: [episodeURL])
        let loader = fake.makeLoader()

        let first = Task { await loader.resolve([episodeURL]) }
        while !fake.isWaiting(on: episodeURL) { await Task.yield() }
        await loader.resolve([otherURL])
        fake.release(episodeURL)
        await first.value

        XCTAssertTrue(loader.image === otherImage)
        XCTAssertNil(loader.displayImage(for: [episodeURL]), "the old row's image never comes back")
    }
}

/// An image loader with fixed answers; `gated` URLs wait until released.
@MainActor
private final class FakeImageSource {
    private let images: [URL: UIImage]
    private let cachedImages: [URL: UIImage]
    private var gated: Set<URL>
    private var waiting: [URL: CheckedContinuation<Void, Never>] = [:]
    private(set) var loads: [URL] = []

    init(_ images: [URL: UIImage], cached: [URL: UIImage] = [:], gated: Set<URL> = []) {
        self.images = images
        self.cachedImages = cached
        self.gated = gated
    }

    func makeLoader() -> EpisodeArtworkLoader {
        EpisodeArtworkLoader(
            load: { [unowned self] url in await self.load(url) },
            cached: { [unowned self] url in self.cachedImages[url] }
        )
    }

    func isWaiting(on url: URL) -> Bool { waiting[url] != nil }

    func release(_ url: URL) {
        gated.remove(url)
        waiting.removeValue(forKey: url)?.resume()
    }

    private func load(_ url: URL) async -> UIImage? {
        loads.append(url)
        if gated.contains(url) {
            await withCheckedContinuation { waiting[url] = $0 }
        }
        return images[url]
    }
}

final class EpisodeSnippetTests: XCTestCase {
    func testMarkupOnlyAndBlankDescriptionsHaveNoSnippet() {
        XCTAssertNil("<p></p><br/><img src=\"x.jpg\">".plainTextSnippet)
        XCTAssertNil("   \n\t ".plainTextSnippet)
        XCTAssertNil("".plainTextSnippet)
    }

    func testBlockBoundariesBecomeSpaces() {
        XCTAssertEqual("<p>First part.</p><p>Second part.</p>".plainTextSnippet, "First part. Second part.")
        XCTAssertEqual("Line one<br>Line two<BR/>Line three".plainTextSnippet, "Line one Line two Line three")
        XCTAssertEqual("<ul><li>One</li><li>Two</li></ul>".plainTextSnippet, "One Two")
    }

    func testInlineTagsDoNotSplitWords() {
        XCTAssertEqual("A <b>bold</b>ly placed <a href=\"https://example.com\">link</a>.".plainTextSnippet,
                       "A boldly placed link.")
    }

    func testPlainTextComparisonsSurvive() {
        XCTAssertEqual("When a < b and c > d".plainTextSnippet, "When a < b and c > d")
    }

    func testEntitiesAreDecodedOnce() {
        XCTAssertEqual("Tom &amp; Jerry &#8217;s &#x2014; &hellip;".plainTextSnippet,
                       "Tom & Jerry \u{2019}s \u{2014} …")
        XCTAssertEqual("Show &amp;lt;notes&amp;gt;".plainTextSnippet, "Show &lt;notes&gt;")
        XCTAssertEqual("Unknown &madeup; stays".plainTextSnippet, "Unknown &madeup; stays")
        XCTAssertEqual("A&#0;B &#x7;C".plainTextSnippet, "A B C", "control characters become spaces")
    }

    func testWhitespaceAndLineBreaksCollapse() {
        XCTAssertEqual("  One\n\n  two\t\tthree&nbsp;four  ".plainTextSnippet, "One two three four")
    }

    func testLongTextIsCapped() {
        let snippet = String(repeating: "word ", count: 400).plainTextSnippet
        XCTAssertEqual(snippet?.count, 300)
    }

    func testUnclosedTagsStayFast() {
        let hostile = String(repeating: "<a", count: 50_000) + "<p>Real text</p>"
        let start = Date()
        _ = hostile.plainTextSnippet
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "a malformed description can't stall a row")
    }

    func testLongMarkupOnlyDescriptionReadsOnlyTheBudget() {
        let markup = String(repeating: "<span></span>", count: String.snippetScanLimit)
        XCTAssertNil(markup.plainTextSnippet)
        XCTAssertNil((markup + "Text past the budget").plainTextSnippet,
                     "text beyond the scan limit is never reached")
        XCTAssertEqual(("<p></p>Early text" + markup).plainTextSnippet, "Early text")
    }

    func testOversizedTagIsDroppedWithinTheBudgetAndEndsTheScanPastIt() {
        let style = String(repeating: "x", count: 2_000)
        XCTAssertEqual("Before <span style=\"\(style)\">after".plainTextSnippet, "Before after",
                       "a long tag that closes in time is dropped like any other")
        let huge = String(repeating: "x", count: String.snippetScanLimit * 4)
        XCTAssertEqual("Before <img src=\"\(huge)\">after".plainTextSnippet, "Before",
                       "a tag still open at the limit ends the scan; its attributes never show")
        XCTAssertNil("<img src=\"\(huge)\">after".plainTextSnippet)
    }

    func testEmojiAndMixedHebrewEnglishAreKept() {
        XCTAssertEqual("<p>שיחה עם guest 🎙️ על AI</p>".plainTextSnippet, "שיחה עם guest 🎙️ על AI")
    }
}

@MainActor
final class EpisodeRowModelTests: XCTestCase {
    private func model(
        duration: TimeInterval? = 3600,
        position: TimeInterval = 0,
        isPlayed: Bool = false,
        showTitle: String? = "Show",
        publishedDate: Date? = nil
    ) -> EpisodeRowModel {
        EpisodeRowModel(
            id: UUID(),
            title: "Title",
            showTitle: showTitle,
            publishedDate: publishedDate,
            duration: duration,
            position: position,
            isPlayed: isPlayed
        )
    }

    func testProgressNeedsAStartedUnfinishedEpisodeOfFiniteLength() {
        XCTAssertNil(model(position: 0).progress)
        XCTAssertNil(model(duration: nil, position: 30).progress)
        XCTAssertNil(model(duration: 0, position: 30).progress)
        XCTAssertNil(model(duration: .infinity, position: 30).progress)
        XCTAssertNil(model(duration: 3600, position: .nan).progress)
        XCTAssertNil(model(position: 30, isPlayed: true).progress)
        XCTAssertEqual(model(position: 900).progress, 0.25)
        XCTAssertEqual(model(position: 9000).progress, 1, "clamped")
        XCTAssertEqual(model(position: 9000).timeLabel, "1 min left", "never 0 min")
    }

    func testTimeLabel() {
        XCTAssertEqual(model().timeLabel, "1 h")
        XCTAssertEqual(model(position: 1200).timeLabel, "40 min left")
        XCTAssertEqual(model(isPlayed: true).timeLabel, "Played")
        XCTAssertNil(model(duration: nil).timeLabel)
        XCTAssertNil(model(duration: .nan).timeLabel)
    }

    func testDetailOrderPerList() {
        let date = Calendar.current.date(byAdding: .day, value: -3, to: .now)
        let row = model(publishedDate: date)
        XCTAssertEqual(row.detailParts(for: .show), ["3d", "1 h"])
        XCTAssertEqual(row.detailParts(for: .queue), ["1 h", "3d"])
        XCTAssertEqual(model(duration: nil).detailParts(for: .queue), [], "missing parts leave no separators")
        XCTAssertEqual(model(isPlayed: true).detailParts(for: .show, omitsPlayed: true), [])
    }

    func testShowTitleOnlyWhereShowsMix() {
        XCTAssertNil(model().visibleShowTitle(for: .show))
        XCTAssertEqual(model().visibleShowTitle(for: .queue), "Show")
        XCTAssertEqual(model().visibleShowTitle(for: .library), "Show")
        XCTAssertNil(model(showTitle: "  ").visibleShowTitle(for: .queue))
    }

    func testAccessibilityLabelSaysStateInWords() {
        var row = model()
        XCTAssertEqual(row.accessibilityLabel(for: .show), "Title, 1 h, Unplayed")
        XCTAssertEqual(row.accessibilityLabel(for: .queue), "Title, Show, 1 h")
        row.isCurrent = true
        row.isPlaying = true
        XCTAssertEqual(row.accessibilityLabel(for: .queue), "Title, Show, 1 h, Playing")
        row.isPlaying = false
        XCTAssertEqual(row.accessibilityLabel(for: .queue), "Title, Show, 1 h, Paused")
        XCTAssertEqual(model(isPlayed: true).accessibilityLabel(for: .show), "Title, Played")
        XCTAssertEqual(model(isPlayed: true).accessibilityLabel(for: .show, omitsPlayed: true), "Title",
                       "the Played control that follows says it")
    }

    func testSnippetOnlyOnShowPages() {
        var row = model()
        row.description = "<p>About this episode</p>"
        XCTAssertEqual(row.snippet(for: .show), "About this episode")
        XCTAssertNil(row.snippet(for: .queue))
        XCTAssertNil(row.snippet(for: .library))
        row.description = "<p>Changed</p>"
        XCTAssertEqual(row.snippet(for: .show), "Changed", "a new description replaces the cached one")
    }
}
