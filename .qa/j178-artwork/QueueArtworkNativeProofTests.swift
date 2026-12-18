import CFNetwork
import Foundation
import GRDB
import JimmyKit
import SwiftUI
import UIKit
import XCTest
@testable import Jimmy

/// Test-only exact-source probe. The origin is an isolated macOS host loopback fixture.
@MainActor
final class QueueArtworkNativeProofTests: XCTestCase {
    private let origin = URL(string: "http://127.0.0.1:17328/__J178_NONCE__")!
    private var window: UIWindow?
    private var host: UIHostingController<AnyView>?
    private let orange: RGB = (255, 72, 6)
    private let green: RGB = (20, 231, 64)
    private let phaseExpectsMiniFix = __J178_EXPECTS_MINI_FIX__
    private let yellow: RGB = (247, 222, 29)
    private let cyan: RGB = (35, 231, 220)
    private let pink: RGB = (255, 35, 189)
    private typealias RGB = (UInt8, UInt8, UInt8)

    func testScreenshotArtworkMatrix() async throws {
        try requireDirectLoopback()
        let initial = try await stats()
        XCTAssertEqual(initial.episodeAttempts, 0)
        XCTAssertEqual(initial.ownerAttempts, 0)
        XCTAssertFalse(initial.recovered, "Each proof needs a fresh loopback origin")
        let model = try makeModel()
        let store = try XCTUnwrap(model.readyStore)
        let first = show(feed: "a", cover: "stable-orange.png")
        let second = show(feed: "b", cover: "other-green.png") // Same title, distinct owner/feed.
        let unstable = show(feed: "c", cover: "unstable-owner.png")
        let a = episode("A1 explicit broken image, show fallback", owner: first.id, cover: "absent.png")
        let b = episode("A2 no episode image, same show", owner: first.id, cover: nil)
        let c = episode("B distinct owner, same show name", owner: second.id, cover: nil)
        let d = episode("C unchanged row, temporarily unavailable image", owner: unstable.id, cover: "unstable-episode.png")
        try await store.restore(podcasts: [first, second, unstable], episodes: [a, b, c, d], progress: [], bookmarks: [])
        for (index, ep) in [a, b, c, d].enumerated() { try await store.enqueue(ep.id, at: index + 1) }
        mount(try newWindow(), model: model, handoff: nil)
        try await waitUntil("same/different owner covers and both retries exhausted") {
            let status = try await self.stats()
            let image = try self.capture()
            guard let af = J178ProofGeometry.rows[a.id], let bf = J178ProofGeometry.rows[b.id],
                  let cf = J178ProofGeometry.rows[c.id], let df = J178ProofGeometry.rows[d.id] else { return false }
            return status.episodeAttempts >= 6 && status.ownerAttempts >= 6
                && self.matches(image, af, self.orange) && self.matches(image, bf, self.orange)
                && self.matches(image, cf, self.green) && !self.matches(image, cf, self.orange)
                && !self.matches(image, df, self.cyan) && !self.matches(image, df, self.yellow)
        }
        let before = try capture()
        let originalBounds = try XCTUnwrap(J178ProofGeometry.rows[d.id])
        attach(before, "01-owner-fallback-and-both-origins-failed")

        // Allow both final HTTP failures to reach the attached row before reopening the origin.
        try await Task.sleep(for: .seconds(1))
        let exhausted = try await stats()
        var recover = URLRequest(url: url("recover"))
        recover.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: recover)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        // No reload, metadata write, scrolling, or view identity change in this interval.
        try await Task.sleep(for: .seconds(18))
        let unchanged = try capture()
        let currentBounds = try XCTUnwrap(J178ProofGeometry.rows[d.id])
        XCTAssertEqual(currentBounds, originalBounds)
        let unchangedEpisode = matches(unchanged, currentBounds, cyan)
        let unchangedOwner = matches(unchanged, currentBounds, yellow)
        let unchangedStatus = try await stats()
        attach(unchanged, "02-same-visible-row-after-both-origins-recover")
        print("J178_ART_ROWS equalOwner=true distinctOwner=true unchangedEpisode=\(unchangedEpisode) unchangedOwner=\(unchangedOwner) episodeBefore=\(exhausted.episodeAttempts) ownerBefore=\(exhausted.ownerAttempts) episodeAfter=\(unchangedStatus.episodeAttempts) ownerAfter=\(unchangedStatus.ownerAttempts)")
        if !unchangedEpisode {
            // Positive control after the unchanged-row measurement, never a release pass by itself.
            let oldWindow = try XCTUnwrap(window)
            oldWindow.rootViewController = UIHostingController(rootView: AnyView(Color.black))
            try await Task.sleep(for: .milliseconds(100))
            mount(oldWindow, model: model, handoff: nil)
            try await waitUntil("same row after remount") {
                guard let frame = J178ProofGeometry.rows[d.id] else { return false }
                return try self.matches(self.capture(), frame, self.cyan)
            }
            attach(try capture(), "03-positive-control-same-row-after-remount")
        }
        window?.isHidden = true
        try requireDirectLoopback()
    }

    func testRetainedCurrentOwnerWithAndWithoutHandoffEnvironment() async throws {
        try requireDirectLoopback()
        _ = try await stats()
        for withHandoff in [false, true] {
            let model = try makeModel()
            let store = try XCTUnwrap(model.readyStore)
            let retained = show(feed: withHandoff ? "retained-on" : "retained-off", cover: nil)
            let priorOwner = show(feed: withHandoff ? "prior-on" : "prior-off", cover: "stable-orange.png")
            let prior = episode("Previously loaded", owner: priorOwner.id, cover: nil)
            try await store.restore(podcasts: [priorOwner], episodes: [prior], progress: [], bookmarks: [])
            let preview = episode("Queue-only retained owner", owner: nil, cover: nil)
            guard case let .appended(id) = try await store.appendPreviewEpisode(preview, from: retained) else {
                return XCTFail("Could not seed retained episode")
            }
            let lookup = try await store.episode(id: id)
            let stored = try XCTUnwrap(lookup)
            let actualOwner = try XCTUnwrap(stored.podcastID)
            XCTAssertNil(stored.artworkURL)
            let followed = try await store.podcasts()
            XCTAssertFalse(followed.contains { $0.id == actualOwner })
            // Install fixture metadata after queue-only insertion (whose episode art stayed nil),
            // but before starting the actual observation. Two independent GRDB pools do not
            // guarantee cross-pool observation notifications; the late-update test uses one pool.
            let pool = try proofDatabasePool()
            let storedCover = url("retained-pink.png").absoluteString
            try await pool.write { db in
                try db.execute(sql: "UPDATE podcasts SET artworkURL=? WHERE id=?",
                               arguments: [storedCover, actualOwner.uuidString])
            }
            try pool.close()
            _ = await model.play(stored, startPlaying: false)
            XCTAssertEqual(model.playback?.currentEpisode?.id, id)
            let handoff: QueueArtworkHandoff? = withHandoff ? QueueArtworkHandoff() : nil
            mount(try newWindow(), model: model, handoff: handoff)
            try await waitUntil("retained pink in exact Queue bound and mounted accessory") {
                guard let row = J178ProofGeometry.rows[id], J178ProofGeometry.mini != nil else { return false }
                return try self.matches(self.capture(), row, self.pink)
            }
            if phaseExpectsMiniFix {
                try await waitUntil("fixed retained cover in measured mini bound", seconds: 8) {
                    guard let frame = J178ProofGeometry.mini else { return false }
                    return try self.matches(self.capture(), frame, self.pink)
                }
            } else {
                // Stable valid origin/control row; no-handoff baseline must stay blank across its own window.
                for _ in 0..<12 {
                    let frame = try XCTUnwrap(J178ProofGeometry.mini)
                    XCTAssertFalse(try matches(capture(), frame, pink))
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            let image = try capture()
            let miniFrame = try XCTUnwrap(J178ProofGeometry.mini)
            let miniPink = matches(image, miniFrame, pink)
            XCTAssertEqual(miniPink, phaseExpectsMiniFix)
            print("J178_ART_MINI handoffEnvironment=\(withHandoff) matched=\(miniPink) anchored=true")
            attach(image, withHandoff ? "05-retained-owner-handoff-environment" : "04-retained-owner-no-handoff")
            if let handoff {
                // Mount and observe the real components throughout; the method calls emulate an
                // explicit Queue Play, not a physical touch/gesture automation claim.
                _ = await model.play(prior, startPlaying: false)
                try await waitUntil("prior cover visible in mini") {
                    guard let frame = J178ProofGeometry.mini else { return false }
                    return try self.matches(self.capture(), frame, self.orange)
                }
                _ = try XCTUnwrap(J178ProofGeometry.rows[id])
                _ = try XCTUnwrap(J178ProofGeometry.mini)
                let token = try XCTUnwrap(handoff.tapped(episodeID: id, currentEpisodeID: prior.id,
                                                        reduceMotion: false), "Mounted source/destination not eligible")
                _ = await model.play(stored, startPlaying: false)
                handoff.playbackChanged(to: id)
                await handoff.accepted(token) { model.playback?.currentEpisode?.id == id }
                XCTAssertEqual(handoff.flight?.episodeID, id)
                try await waitUntil("retained cover after mounted artwork flight", seconds: 8) {
                    guard handoff.flight == nil, let frame = J178ProofGeometry.mini else { return false }
                    return try self.matches(self.capture(), frame, self.pink)
                }
                attach(try capture(), "06-retained-owner-after-mounted-queue-handoff")
            }
            window?.isHidden = true
        }
        try requireDirectLoopback()
    }

    private struct Stats: Decodable { let episodeAttempts: Int; let ownerAttempts: Int; let recovered: Bool }
    /// No fixture URL may be contacted before the simulator's effective CFNetwork route is
    /// confirmed direct. A PAC/auto-proxy result, missing settings, or malformed result fails.
    private func requireDirectLoopback() throws {
        let settings = try XCTUnwrap(CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
                                     "Cannot verify simulator proxy settings")
        let endpoints = ["stats", "recover", "sample.wav", "a.xml", "b.xml", "c.xml", "absent.png",
                         "prior-on.xml", "prior-off.xml", "retained-on.xml", "retained-off.xml",
                         "stable-orange.png", "other-green.png", "unstable-episode.png",
                         "unstable-owner.png", "retained-pink.png"]
        for endpoint in endpoints {
            let candidate = url(endpoint)
            guard candidate.scheme == "http", candidate.host == "127.0.0.1", candidate.port == 17328,
                  let routes = CFNetworkCopyProxiesForURL(candidate as CFURL, settings).takeRetainedValue()
                    as? [[String: Any]],
                  routes.count == 1,
                  let route = routes.first?[kCFProxyTypeKey as String] as? String,
                  route == kCFProxyTypeNone as String else {
                XCTFail("Simulator fixture route was not proven direct")
                throw ProofTimeout(label: "fixture direct routing")
            }
        }
    }

    private func stats() async throws -> Stats {
        let (data, response) = try await URLSession.shared.data(from: url("stats"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Stats.self, from: data)
    }
    private func url(_ path: String) -> URL { origin.appendingPathComponent(path) }
    private func show(feed: String, cover: String?) -> JimmyKit.Podcast {
        JimmyKit.Podcast(title: "Synthetic Same Show", cleanTitle: "Synthetic Same Show", author: "Fixture",
                feedURL: url("\(feed).xml"), artworkURL: cover.map(url))
    }
    private func episode(_ title: String, owner: UUID?, cover: String?) -> JimmyKit.Episode {
        JimmyKit.Episode(podcastID: owner, title: title, audioURL: url("sample.wav"), artworkURL: cover.map(url))
    }
    private var databasePath: String?
    private func makeModel() throws -> AppModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("artwork-proof.sqlite").path
        databasePath = path
        return AppModel(databasePath: path)
    }
    private func proofDatabasePool() throws -> DatabasePool {
        try DatabasePool(path: XCTUnwrap(databasePath))
    }
    private func newWindow() throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let w = UIWindow(windowScene: scene)
        window = w
        return w
    }
    private func mount(_ w: UIWindow, model: AppModel, handoff: QueueArtworkHandoff?) {
        J178ProofGeometry.rows = [:]
        J178ProofGeometry.mini = nil
        let content = VStack(spacing: 0) {
            NavigationStack { QueueView() }
            NativeMiniPlayerView(onTap: {}).frame(height: 52)
        }
        .overlay { if let handoff { QueueArtworkFlightOverlay(handoff: handoff) } }
        .environment(model)
        .environment(handoff)
        .environment(\.colorScheme, .dark)
        let hosting = UIHostingController(rootView: AnyView(content))
        hosting.overrideUserInterfaceStyle = .dark
        w.rootViewController = hosting
        w.makeKeyAndVisible()
        host = hosting
    }
    private func capture() throws -> UIImage {
        let view = try XCTUnwrap(window)
        view.layoutIfNeeded()
        XCTAssertFalse(view.bounds.isEmpty)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }
    private func attach(_ image: UIImage, _ name: String) {
        guard let png = image.pngData() else { XCTFail("Named PNG encoding failed"); return }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "j178-artwork-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    /// Compare the central pixels of the actual measured component, never the whole frame.
    private func matches(_ image: UIImage, _ frame: CGRect, _ rgb: RGB) -> Bool {
        guard image.imageOrientation == .up, let cg = image.cgImage,
              frame.minX >= 0, frame.minY >= 0, frame.maxX <= image.size.width, frame.maxY <= image.size.height,
              frame.width >= 10, frame.height >= 10,
              let crop = cg.cropping(to: frame.insetBy(dx: frame.width * 0.25, dy: frame.height * 0.25).integral)
        else { return false }
        let w = crop.width, h = crop.height
        var rgba = [UInt8](repeating: 0, count: h * w * 4)
        return rgba.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            var matching = 0
            for i in stride(from: 0, to: w*h*4, by: 4) {
                if abs(Int(b[i]) - Int(rgb.0)) < 14 && abs(Int(b[i+1]) - Int(rgb.1)) < 14
                    && abs(Int(b[i+2]) - Int(rgb.2)) < 14 { matching += 1 }
            }
            return matching > w*h/2
        }
    }
    private func waitUntil(_ label: String, seconds: Int64 = 40, _ check: @MainActor () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        if let image = try? capture() { attach(image, "failed-\(label)") }
        throw ProofTimeout(label: label)
    }
    private struct ProofTimeout: Error { let label: String }
}
