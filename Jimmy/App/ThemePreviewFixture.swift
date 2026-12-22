#if DEBUG
import JimmyKit
import UIKit

/// Original, offline artwork for the simulator. This can only run in a disposable demo library.
enum ThemePreviewFixture {
    static var isRequested: Bool {
        DemoLibrary.isRequested() && ProcessInfo.processInfo.environment["JIMMY_DEMO_FIXTURE"] == "theme-preview"
    }

    static var isQueuePaintProof: Bool {
        DemoLibrary.isRequested() && ProcessInfo.processInfo.environment["JIMMY_DEMO_FIXTURE"] == "playback-queue-layout"
    }

    /// Independent screenshot lane, deliberately preview-only and available only with disposable fixtures.
    static var launchPreview: JimmyThemeChoice? {
        guard isRequested || isQueuePaintProof,
              let key = ProcessInfo.processInfo.environment["JIMMY_DEMO_THEME_PREVIEW"] else { return nil }
        return JimmyThemeChoice(key: key)
    }

    static func queueCustomPreview(using presets: [JimmyStockTheme]) -> JimmyThemeAppearance? {
        guard isQueuePaintProof, ProcessInfo.processInfo.environment["JIMMY_DEMO_THEME_PREVIEW"] == "queue-proof-custom",
              let base = presets.first(where: { $0.id == "nightshade" }) else { return nil }
        var draft = base.palette.normal
        draft["accent"] = "#D6BBFF"
        guard let palette = try? JimmyThemeValidation.build(from: draft, scheme: base.scheme).get() else { return nil }
        return .init(name: "Queue custom proof", scheme: base.scheme, palette: palette)
    }

    /// Explicit debug-only correctness fixture. Normal app loads always use the bundled artifact receipt.
    static func testCatalog() -> JimmyThemeCatalog? {
        guard (isRequested || isQueuePaintProof), persistenceID != nil,
              let encoded = ProcessInfo.processInfo.environment["JIMMY_THEME_CORRECTNESS_FIXTURE"],
              let data = Data(base64Encoded: encoded), data.count <= 16_384,
              let catalog = try? JSONDecoder().decode(JimmyThemeCatalog.self, from: data),
              catalog.catalogVersion.hasPrefix("0.0.0-fixture."), catalog.schemaVersion == 1,
              catalog.colorSpace == "sRGB", catalog.presets.count >= 6,
              Set(catalog.presets.map(\.id)).count == catalog.presets.count,
              catalog.presets.allSatisfy({ $0.palette.hasAllRoles && JimmyThemeValidation.isReadable($0.palette, scheme: $0.scheme) }) else { return nil }
        return catalog
    }

    static var persistenceID: UUID? {
        let value = ProcessInfo.processInfo.environment["JIMMY_DEMO_THEME_PERSISTENCE_ID"]
        return value.flatMap(UUID.init(uuidString:))
    }

    static var opensPicker: Bool {
        isRequested && ProcessInfo.processInfo.environment["JIMMY_DEMO_THEME_PICKER"] == "1"
    }

    /// Gives the capture script an app-owned readiness signal, rather than guessing from a launch delay.
    static func reportReady(screen: String) {
        guard isRequested, let token = ProcessInfo.processInfo.environment["JIMMY_DEMO_THEME_CAPTURE_TOKEN"],
              UUID(uuidString: token) != nil else { return }
        let ready = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("theme-\(token).ready")
        try? Data(screen.utf8).write(to: ready, options: .atomic)
    }

    static func seed(into model: AppModel) async throws {
        guard let store = model.readyStore, try await store.podcasts().isEmpty else { return }
        let directory = URL(fileURLWithPath: DemoLibrary.makeDatabasePath()).deletingLastPathComponent()
        let shows: [(String, String, String, UIColor, UIColor)] = [
            ("Field Notes", "A closer look", "FIELD\nNOTES", UIColor(red: 0.89, green: 0.66, blue: 0.36, alpha: 1),
             UIColor(red: 0.30, green: 0.15, blue: 0.11, alpha: 1)),
            ("Late Edition", "Ideas after dark", "LATE\nEDITION", UIColor(red: 0.30, green: 0.37, blue: 0.52, alpha: 1),
             UIColor(red: 0.95, green: 0.87, blue: 0.75, alpha: 1)),
            ("Open Water", "Stories from the coast", "OPEN\nWATER", UIColor(red: 0.19, green: 0.43, blue: 0.43, alpha: 1),
             UIColor(red: 0.82, green: 0.95, blue: 0.87, alpha: 1))
        ]
        for (index, show) in shows.enumerated() {
            let coverURL = directory.appendingPathComponent("theme-cover-\(index).png")
            try cover(title: show.2, paper: show.3, ink: show.4, index: index).write(to: coverURL, options: .atomic)
            guard let feedURL = URL(string: "https://example.invalid/theme-preview-\(index).xml") else { continue }
            let podcast = JimmyKit.Podcast(title: show.0, cleanTitle: show.0, author: show.1, feedURL: feedURL,
                                           artworkURL: coverURL)
            let episode = JimmyKit.Episode(podcastID: podcast.id, title: "The road after sunrise",
                                          publishedDate: .now, duration: 2200, artworkURL: coverURL, isNew: true)
            try await store.addLocalEpisode(episode, to: podcast)
            try await store.enqueue(episode.id, at: index + 1)
        }
    }

    private static func cover(title: String, paper: UIColor, ink: UIColor, index: Int) throws -> Data {
        let size = CGSize(width: 240, height: 240)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            paper.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ink.withAlphaComponent(0.23).setStroke()
            let ring = UIBezierPath(ovalIn: CGRect(x: 117 - CGFloat(index) * 22, y: -12, width: 155, height: 155))
            ring.lineWidth = 19
            ring.stroke()
            let type: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 34, weight: .black),
                                                       .foregroundColor: ink, .kern: -1.1]
            (title as NSString).draw(in: CGRect(x: 19, y: 135, width: 205, height: 95), withAttributes: type)
        }
        guard let bytes = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        return bytes
    }
}
#endif
