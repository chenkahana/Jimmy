import Foundation
import JimmyKit
import OSLog
import ObjectiveC
import UIKit

@MainActor
enum CK244Fixture {
    static let enabled = ProcessInfo.processInfo.environment["CK244_MODE"] != nil
    static let mode = ProcessInfo.processInfo.environment["CK244_MODE"] ?? ""
    static let log = Logger(subsystem: "com.chenkahana.Jimmy.CK244", category: "proof")
    private static var taps: [String: (action: UInt64, touchEnd: UInt64?)] = [:]
    fileprivate static var lastTouchEnd: UInt64?
    private static var touchObserverInstalled = false

    static func installTouchObserver() {
        guard enabled, !touchObserverInstalled,
              let original = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.sendEvent(_:))),
              let trace = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.ck244SendEvent(_:))) else { return }
        method_exchangeImplementations(original, trace)
        touchObserverInstalled = true
    }

    static func tap(_ title: String) {
        guard enabled else { return }
        let action = DispatchTime.now().uptimeNanoseconds
        let touch = lastTouchEnd.flatMap { $0 <= action && action - $0 < 250_000_000 ? $0 : nil }
        lastTouchEnd = nil
        taps[title] = (action, touch)
    }

    static func request(_ title: String) {
        guard enabled, let start = taps.removeValue(forKey: title) else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let touchDelta = start.touchEnd.map { Int64(now - $0) } ?? -1
        log.notice("REQUEST \(mode, privacy: .public) \(title, privacy: .public) start=\(start.action) delta_ns=\(now - start.action) touch_ns=\(touchDelta)")
    }

    /// Hosted fixture only: keep the visible mini player and render its artwork normally,
    /// but feed an invalid target rect into the visual handoff registration.
    static func destinationFrame(_ frame: CGRect) -> CGRect {
        guard mode == "invalid-anchor" else { return frame }
        let wasVisible = frame.width > 0 && frame.height > 0
        log.notice("INVALID_DESTINATION visibleSlot=\(wasVisible) forcedZero=true")
        return .zero
    }

    static func seed(_ model: AppModel) async {
        guard let store = model.readyStore else { return }
        do {
            let podcast = JimmyKit.Podcast(title: "CK Audio Lab", cleanTitle: "CK Audio Lab",
                author: "Jimmy QA", feedURL: URL(string: "https://example.invalid/ck244")!)
            let rate = 8_000
            let length = rate * 180
            var wave = Data()
            func ascii(_ s: String) { wave.append(contentsOf: s.utf8) }
            func field<T: FixedWidthInteger>(_ number: T) {
                var bytes = number.littleEndian
                withUnsafeBytes(of: &bytes) { wave.append(contentsOf: $0) }
            }
            ascii("RIFF"); field(UInt32(36 + length * 2)); ascii("WAVEfmt ")
            field(UInt32(16)); field(UInt16(1)); field(UInt16(1)); field(UInt32(rate))
            field(UInt32(rate * 2)); field(UInt16(2)); field(UInt16(16))
            ascii("data"); field(UInt32(length * 2)); wave.append(Data(count: length * 2))
            let audio = FileManager.default.temporaryDirectory.appendingPathComponent("ck244-tone.wav")
            try wave.write(to: audio, options: .atomic)
            let names = ["Alder", "Birch", "Cedar", "Dogwood"]
            let colors: [UIColor] = [.systemCyan, .systemOrange, .systemPurple, .systemGreen]
            var first: JimmyKit.Episode?
            for (index, name) in names.enumerated() {
                let url: URL? = URL(string: "https://example.invalid/ck244/\(name).png")
                if let url {
                    let size = CGSize(width: 120, height: 120)
                    let image = UIGraphicsImageRenderer(size: size).image { ctx in
                        colors[index].setFill()
                        ctx.fill(CGRect(origin: .zero, size: size))
                        (String(name.prefix(1)) as NSString).draw(at: CGPoint(x: 40, y: 32), withAttributes: [
                            .font: UIFont.boldSystemFont(ofSize: 52), .foregroundColor: UIColor.white
                        ])
                    }
                    BulletproofImageCache.shared.ck244Seed(image, for: url)
                }
                let episode = JimmyKit.Episode(podcastID: podcast.id, title: name, audioURL: audio,
                    duration: 180, artworkURL: url)
                try await store.addLocalEpisode(episode, to: podcast)
                await model.enqueue(episode.id)
                if first == nil { first = episode }
            }
            if mode != "first-play", let first { await model.play(first, startPlaying: false) }
            log.notice("FIXTURE \(mode, privacy: .public) reduce=\(UIAccessibility.isReduceMotionEnabled)")
        } catch {
            log.error("FIXTURE_ERROR \(String(describing: error), privacy: .public)")
        }
    }
}

@MainActor private extension UIApplication {
    @objc dynamic func ck244SendEvent(_ event: UIEvent) {
        if event.type == .touches, event.allTouches?.contains(where: { $0.phase == .ended }) == true {
            CK244Fixture.lastTouchEnd = DispatchTime.now().uptimeNanoseconds
        }
        ck244SendEvent(event) // exchanged with the original implementation in this fixture only
    }
}
