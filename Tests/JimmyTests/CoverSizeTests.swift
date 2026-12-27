import Synchronization
import UIKit
import XCTest
@testable import Jimmy

/// A cover is decoded at the size it is shown, off the main thread, and downloaded once for every size.
@MainActor
final class CoverSizeTests: XCTestCase {
    private let requests = Requests()

    override func tearDown() async throws {
        LibraryStubURLProtocol.handler = nil
        try await super.tearDown()
    }

    func testASizeIsTheSmallestThatIsSharp() {
        XCTAssertEqual([44, 60, 100, 101, 200, 201, 390, 900].map { CoverSize(points: $0) },
                       [.row, .row, .row, .tile, .tile, .full, .full, .full])
    }

    func testEachSizeIsDecodedAtThatSizeFromOneDownload() async throws {
        let cache = makeCache(cover: CGSize(width: 1_800, height: 1_800))
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/square.jpg"))

        let row = await cache.loadImage(from: url, size: .row)
        XCTAssertEqual(row?.size, CGSize(width: 300, height: 300))
        // Enough for a page to show at once, but not to stop there.
        XCTAssertTrue(cache.memoryCachedImage(for: url) === row)
        XCTAssertNil(cache.memoryCachedImage(for: url, size: .full))

        let full = await cache.loadImage(from: url, size: .full)
        XCTAssertEqual(full?.size, CGSize(width: 1_500, height: 1_500))
        XCTAssertTrue(cache.memoryCachedImage(for: url) === full)
        let tile = await cache.loadImage(from: url, size: .tile)
        XCTAssertTrue(tile === full, "A larger one in memory is sharp enough")
        XCTAssertEqual(requests.count, 1)
    }

    func testRowsThatAskAtOnceShareOneImage() async throws {
        let cache = makeCache(cover: CGSize(width: 900, height: 900))
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/shared.jpg"))

        async let first = cache.loadImage(from: url, size: .row)
        async let second = cache.loadImage(from: url, size: .row)
        let images = await [first, second]

        XCTAssertNotNil(images[0])
        XCTAssertTrue(images[0] === images[1])
        XCTAssertEqual(requests.count, 1)
    }

    func testAWideCoverKeepsItsShortSideSharpAndASmallOneKeepsItsSize() async throws {
        let url = try XCTUnwrap(URL(string: "https://covers.invalid/other.jpg"))
        let wide = await makeCache(cover: CGSize(width: 1_600, height: 800)).loadImage(from: url, size: .row)
        XCTAssertEqual(wide?.size, CGSize(width: 600, height: 300))
        let small = await makeCache(cover: CGSize(width: 120, height: 120)).loadImage(from: url, size: .row)
        XCTAssertEqual(small?.size, CGSize(width: 120, height: 120))
    }

    private func makeCache(cover size: CGSize) -> BulletproofImageCache {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let requests = requests
        LibraryStubURLProtocol.handler = { _ in
            requests.add()
            return .ok(data, headers: ["Content-Type": "image/jpeg"])
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        return BulletproofImageCache(diskCache: URLCache(memoryCapacity: 0, diskCapacity: 0),
                                     primarySession: URLSession(configuration: configuration))
    }
}

private nonisolated final class Requests: Sendable {
    private let total = Mutex(0)
    var count: Int { total.withLock { $0 } }
    func add() { total.withLock { $0 += 1 } }
}
