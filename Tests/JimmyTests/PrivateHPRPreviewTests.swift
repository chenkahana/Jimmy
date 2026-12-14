import JimmyKit
import XCTest
@testable import Jimmy

final class PrivateHPRPreviewTests: XCTestCase {
    func testGateRequiresPrivateBuildEnglishAndCurrentReceipt() {
        let formatter = ISO8601DateFormatter()
        let current = formatter.date(from: "2026-12-14T00:00:00Z")!
        let expired = formatter.date(from: "2026-12-27T00:00:00Z")!
        let early = formatter.date(from: "2026-12-12T00:00:00Z")!
        XCTAssertTrue(PrivateHPRPreview.mayOffer(buildEnabled: true, language: "en", now: current))
        XCTAssertFalse(PrivateHPRPreview.mayOffer(buildEnabled: false, language: "en", now: current))
        XCTAssertFalse(PrivateHPRPreview.mayOffer(buildEnabled: true, language: "he", now: current))
        XCTAssertFalse(PrivateHPRPreview.mayOffer(buildEnabled: true, language: "en", now: expired))
        XCTAssertFalse(PrivateHPRPreview.mayOffer(buildEnabled: true, language: "en", now: early))
        XCTAssertNil(PrivateHPRPreview.section(buildEnabled: false, optedIn: true, online: true, language: "en", now: current))
        XCTAssertNil(PrivateHPRPreview.section(buildEnabled: true, optedIn: false, online: true, language: "en", now: current))
        XCTAssertNil(PrivateHPRPreview.section(buildEnabled: true, optedIn: true, online: false, language: "en", now: current))
        let cards = PrivateHPRPreview.section(
            buildEnabled: true, optedIn: true, online: true, language: "en", now: current
        )?.cards
        // Set only by a private lane that also sets JIMMY_PRIVATE_HPR_PREVIEW, so the standard lane's
        // expectation doesn't come from the flag under test.
#if JIMMY_PRIVATE_HPR_PREVIEW_TESTS
        XCTAssertTrue(PrivateHPRPreview.buildEnabled)
        XCTAssertEqual(cards?.count, 1)
        XCTAssertEqual(cards?.first?.host, "Archer72")
        XCTAssertEqual(cards?.first?.show, "Hacker Public Radio")
#else
        XCTAssertFalse(PrivateHPRPreview.buildEnabled, "Standard builds must not enable the private HPR preview")
        XCTAssertNil(cards, "A public build must not have a private snapshot, even with opt-in forced")
#endif
    }

    func testLastEpisodeMarkerCannotBecomeAStoreIDOnRelaunch() {
        let name = "PrivateHPRPreviewTests.\(UUID())"
        let first = UserDefaults(suiteName: name)!
        defer { first.removePersistentDomain(forName: name) }
        first.set(PrivateHPRPreview.restoreMarker, forKey: PrivateHPRPreview.lastEpisodeKey)
        let reopened = UserDefaults(suiteName: name)!
        XCTAssertEqual(PrivateHPRPreview.restoreTarget(in: reopened), .none)
        reopened.set(true, forKey: "autoRestoreLastEpisode")
        XCTAssertEqual(PrivateHPRPreview.restoreTarget(in: reopened), .privatePreview)
        XCTAssertNil(UUID(uuidString: PrivateHPRPreview.restoreMarker))
        let ordinary = UUID()
        reopened.set(ordinary.uuidString, forKey: PrivateHPRPreview.lastEpisodeKey)
        XCTAssertEqual(PrivateHPRPreview.restoreTarget(in: reopened), .library(ordinary))
    }

    func testDeliveryAllowsOnlyTheExactVerifiedHTTPSObject() {
        let host = "hpr.nyc3.cdn.digitaloceanspaces.com"
        let path = "/eps/hpr4787/hpr4787.mp3"
        let exact = "https://\(host)\(path)"
        XCTAssertTrue(PrivateHPRPreview.isApprovedMediaURL(URL(string: exact)!))
        for rejected in [
            "http://\(host)\(path)",
            "https://\(host).invalid\(path)",
            "https://other.nyc3.cdn.digitaloceanspaces.com\(path)",
            "https://\(host):443\(path)",
            "https://user@\(host)\(path)",
            "https://\(host)/eps/hpr4788/hpr4788.mp3",
            "https://\(host)/eps/hpr4787/hpr4787.ogg",
            "\(exact)?variant=modified",
            "\(exact)#fragment",
            "https://hub.hackerpublicradio.org/ccdn.php?filename=/eps/hpr4787/hpr4787.mp3",
            "https://alpha.nl.eu.mirror.hackerpublicradio.org\(path)",
            "https://archive.org/download/hpr4787/hpr4787.mp3"
        ] {
            XCTAssertFalse(PrivateHPRPreview.isApprovedMediaURL(URL(string: rejected)!), rejected)
        }
    }
}
