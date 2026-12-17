import UIKit
import XCTest
@testable import Jimmy

@MainActor
final class QueueArtworkRegressionTests: XCTestCase {
    func testTransientFailureRecoversOnReentryWithoutImmediateRetry() async {
        let fixture = RowFixture()
        let loader = fixture.loader()
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertNil(loader.image)
        fixture.images[fixture.episode] = fixture.episodeImage
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertNil(loader.image)
        XCTAssertEqual(fixture.counts[fixture.episode], 1)
        fixture.time += .seconds(15)
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.episodeImage)
        XCTAssertEqual(fixture.counts[fixture.episode], 2)
    }

    func testWarmMemoryCanUpgradeFallbackDuringCooldown() async {
        let fixture = RowFixture()
        fixture.images[fixture.show] = fixture.showImage
        let loader = fixture.loader()
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.showImage)
        fixture.memory[fixture.episode] = fixture.episodeImage
        await loader.resolve([fixture.episode, fixture.show])
        XCTAssertTrue(loader.image === fixture.episodeImage)
        XCTAssertEqual(fixture.counts[fixture.episode], 1)
        XCTAssertEqual(fixture.counts[fixture.show], 1)
    }

    func testLateShowURLAndNewRowNeverDrawOldCover() async {
        let fixture = RowFixture()
        fixture.images[fixture.show] = fixture.showImage
        let loader = fixture.loader()
        await loader.resolve([])
        XCTAssertNil(loader.image)
        await loader.resolve([fixture.show])
        XCTAssertTrue(loader.image === fixture.showImage)
        XCTAssertNil(loader.displayImage(for: [fixture.episode]))
        await loader.resolve([fixture.episode])
        XCTAssertNil(loader.image)
    }
}

@MainActor
private final class RowFixture {
    let episode = URL(string: "https://fixture.invalid/episode.png")!
    let show = URL(string: "https://fixture.invalid/show.png")!
    let episodeImage = UIImage()
    let showImage = UIImage()
    var time = ContinuousClock.now
    var images: [URL: UIImage] = [:]
    var memory: [URL: UIImage] = [:]
    var counts: [URL: Int] = [:]

    func loader() -> EpisodeArtworkLoader {
        EpisodeArtworkLoader(load: { url in self.counts[url, default: 0] += 1; return self.images[url] },
                             cached: { self.memory[$0] }, now: { self.time })
    }
}
