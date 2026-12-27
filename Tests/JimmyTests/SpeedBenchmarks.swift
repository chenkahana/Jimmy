import GRDB
@testable import JimmyKit
import ImageIO
import SwiftUI
import UIKit
import XCTest
@testable import Jimmy

/// The numbers behind docs/performance.md that need the app's screens. They only run with `make bench`.
///
/// A simulator has no display to miss a frame on, so the time the main thread works per frame counts most:
/// 16.7 ms is all there is at 60 Hz, and 8.3 ms at 120 Hz.
@MainActor
final class SpeedBenchmarks: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(Bench.isOn, "Only with `make bench`")
        // Tools/bench starts its clock at the first of these. The last one tells where a run was stopped.
        Bench.line("started | \(name)")
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        AppModel.current = nil
        try await super.tearDown()
    }

    // MARK: - Scrolling

    func testScrollingAShow() async throws {
        let library = BigLibrary(usualCount: 40)
        let model = try await makeModel(library, started: 200)
        for index in 0..<2 {
            let page = NavigationStack { PodcastDetailView(podcast: library.podcasts[index].asLegacyPodcast()) }.environment(model)
            try await flick("scroll.show page, \(library.episodes[index].count) episodes, no covers", page)
        }

        // The same rows in a collection view, and rows of plain text in the same kind of list: what of the cost
        // is the list, and what is the row?
        let items = library.episodes[0].map { EpisodeListItem(episode: $0, progress: nil, isQueued: false) }
        try await flick("scroll.List of plain text, 600 rows", List(items) { Text($0.episode.title).frame(height: 100) }.listStyle(.plain))
        try await flick("scroll.UICollectionView with the app's rows, 600 rows, prototype",
                        CollectionPage(items: items, model: model).ignoresSafeArea())
    }

    func testScrollingAShowWithCovers() async throws {
        CoverStub.data = Self.cover(side: 1_400)
        URLProtocol.registerClass(CoverStub.self)
        defer { URLProtocol.unregisterClass(CoverStub.self) }
        let library = BigLibrary(usualCount: 40, hasArtwork: true)
        let model = try await makeModel(library)
        let page = NavigationStack { PodcastDetailView(podcast: library.podcasts[0].asLegacyPodcast()) }.environment(model)
        try await flick("scroll.show page, 600 episodes, a 1400 px cover each", page)
        Bench.report("scroll.memory after covers", [Self.memory()], unit: "MB")
    }

    func testAShowPageWhileAnEpisodePlays() async throws {
        let library = BigLibrary(usualCount: 40)
        let model = try await makeModel(library)
        for index in 0..<2 {
            show(NavigationStack { PodcastDetailView(podcast: library.podcasts[index].asLegacyPodcast()) }.environment(model))
            try await Task.sleep(for: .seconds(2))
            var worst: [Double] = []
            for second in 1...5 {
                let watch = FrameWatch()
                try await model.readyStore?.saveProgress(Progress(episodeID: library.episodes[5][0].id, position: Double(second)))
                try await Task.sleep(for: .milliseconds(700))
                worst.append(watch.stop().worstWork)
            }
            Bench.report("showpage.main thread, worst frame after a saved position", worst,
                         note: "\(library.episodes[index].count) episodes, nothing on the page changed")
        }
    }

    // MARK: - Covers

    func testDecodingCovers() async throws {
        for side in [1_400] {
            let data = Self.cover(side: side)
            let note = "\(side) px JPEG, \(data.count / 1_024) KB"
            await Bench.measure("cover.full size, as today", note: note + ", \(side * side * 4 / 1_048_576) MB decoded") {
                _ = UIImage(data: data)?.preparingForDisplay()
            }
            await Bench.measure("cover.at 180 px", note: note + ", 0.1 MB decoded, prototype") {
                guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return }
                _ = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 180
                ] as CFDictionary)
            }
        }
    }

    // MARK: - Tabs

    func testSwitchingTabs() async throws {
        let library = BigLibrary(usualCount: 170)
        let model = try await makeModel(library, started: 2_000, queued: 50)
        AppModel.current = model
        let shell = ShellStore.shared
        let defaults = UserDefaults.standard
        let saved = ["selectedTab", "libraryViewMode"].map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            shell.navigate(to: .queue)
        }
        for mode in ["Shows", "Episodes"] {
            defaults.set(mode, forKey: "libraryViewMode")
            shell.navigate(to: .queue)
            show(AppShell().environment(model).environment(shell).environment(InteractionLatencyTracker.shared).environment(JimmyThemeStore()))
            try await Task.sleep(for: .seconds(2))
            for visit in ["first", "second"] {
                for (name, tab) in [("Library \(mode)", ShellTab.library), ("Search", .search), ("Queue", .queue)] {
                    let watch = FrameWatch()
                    shell.handleUserSelectedTab(tab)
                    try await Task.sleep(for: .milliseconds(900))
                    let frames = watch.stop()
                    Bench.line(String(format: "tab.%@, %@ visit | worst frame %.1f ms | main thread %.1f ms in all | gap %.1f ms",
                                      name, visit, frames.worstWork, frames.work, frames.worstGap))
                }
            }
        }
    }

    // MARK: - Sync and import

    func testSyncAndTheMainThread() async throws {
        let library = BigLibrary(usualCount: 170)
        let model = try await makeModel(library, started: 5_000, queued: 80)
        let store = try XCTUnwrap(model.readyStore)
        let cloud = try await store.sync(with: nil).upload
        var times: [Double] = [], worst: [Double] = []
        for _ in 0..<5 {
            let watch = FrameWatch()
            times.append(try await Bench.time { _ = try await store.sync(with: cloud) })
            worst.append(watch.stop().worstWork)
        }
        Bench.report("sync.from the main actor", times, note: "\(library.count) episodes, 5000 started")
        Bench.report("sync.main thread, worst frame meanwhile", worst)
    }

    func testImporting87Shows() async throws {
        let library = BigLibrary(usualCount: 170)
        let feeds = Dictionary(uniqueKeysWithValues: library.podcasts.indices.map { (library.podcasts[$0].feedURL.absoluteString, library.feed($0)) })
        let megabytes = feeds.values.reduce(0) { $0 + $1.count } / 1_048_576
        LibraryStubURLProtocol.handler = { request in
            guard let data = request.url.flatMap({ feeds[$0.absoluteString] }) else { return .httpError(statusCode: 404) }
            return .ok(data)
        }
        defer { LibraryStubURLProtocol.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryStubURLProtocol.self]
        let model = AppModel(databasePath: AppModel.temporaryDatabasePath(),
                             feedFetcher: FeedFetcher(session: URLSession(configuration: configuration)))
        let session = LibraryImportSession()
        let watch = FrameWatch()
        let time = await Bench.time {
            await session.run(ImportResult(feeds: library.podcasts.map { ImportedFeed(feedURL: $0.feedURL, title: $0.title) }, skipped: []), model: model)
        }
        let frames = watch.stop()
        XCTAssertEqual(session.addedCount, BigLibrary.showCount)
        Bench.report("import.87 shows", [time], note: "\(library.count) episodes, \(megabytes) MB of feeds, no network time")
        Bench.report("import.main thread, worst frame meanwhile", [frames.worstWork], note: String(format: "%.0f ms of work in all", frames.work))

        // One show at a time, to see where the time goes.
        let store = try Store(path: AppModel.temporaryDatabasePath())
        var parsing = 0.0, saving = 0.0
        for podcast in library.podcasts {
            guard let data = feeds[podcast.feedURL.absoluteString] else { continue }
            var parsed: ParsedFeed?
            parsing += try await Bench.time {
                parsed = try FeedParser.parse(data: data, podcastID: podcast.id, feedURL: podcast.feedURL)
            }
            let feed = try XCTUnwrap(parsed)
            saving += try await Bench.time { _ = try await store.subscribe(feedURL: podcast.feedURL, parsed: feed) }
        }
        Bench.report("import.parsing, one after another", [parsing])
        Bench.report("import.saving, one after another", [saving])
    }

    // MARK: - From a tap to sound

    func testTapToAudio() async throws {
        let library = BigLibrary(usualCount: 170)
        let model = try await makeModel(library, started: 2_000, queued: 50)
        let playback = try XCTUnwrap(model.playback)
        let engine = try XCTUnwrap(Mirror(reflecting: playback).descendant("engine") as? AVPlayerEngine)
        defer { engine.pause() }
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).wav")
        try Self.writeTone(seconds: 120, to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }

        for (name, boost) in [("boost off", VolumeBoost.off), ("boost on", .normal)] {
            engine.volumeBoost = boost
            var loaded: [Double] = [], heard: [Double] = []
            for index in 0..<4 {
                var episode = library.episodes[6][index]
                episode.audioURL = audio
                let id = episode.id
                try await model.readyStore?.pool.write { db in
                    try db.execute(sql: "UPDATE episodes SET audioURL = ? WHERE id = ?", arguments: [audio.absoluteString, id.uuidString])
                }
                let start = ContinuousClock.now
                await model.play(episode)
                let returned = Bench.milliseconds(start.duration(to: .now))
                let from = engine.currentTime
                while engine.currentTime <= from, start.duration(to: .now) < .seconds(10) { try await Task.sleep(for: .milliseconds(1)) }
                let moving = Bench.milliseconds(start.duration(to: .now))
                if index > 0 {
                    loaded.append(returned)
                    heard.append(moving)
                }
                try await Task.sleep(for: .milliseconds(400))
            }
            Bench.report("tap.play returns, \(name)", loaded, note: "a file on the device")
            Bench.report("tap.sound moves, \(name)", heard, note: "a file on the device")
        }
    }

    // MARK: - Launch

    /// The first launch after the update that brought the search index builds it for the whole library.
    func testFirstLaunchAfterTheSearchIndexUpdate() async throws {
        for usualCount in [87, 170] {
            let library = BigLibrary(usualCount: usualCount)
            let path = AppModel.temporaryDatabasePath()
            try await library.save(in: try Store(path: path))
            var opening: [Double] = [], updating: [Double] = []
            for _ in 0..<3 {
                opening.append(try await Bench.time { _ = try Store(path: path) })
                try await Self.undoSearchIndex(path)
                updating.append(try await Bench.time { _ = try Store(path: path) })
            }
            Bench.report("update.open the library", opening, note: "\(library.count) episodes, nothing to update")
            Bench.report("update.open the library and build the search index", updating, note: "\(library.count) episodes")
        }
    }

    private static func undoSearchIndex(_ path: String) async throws {
        let store = try Store(path: path)
        let undone = try await store.pool.write { db in
            try db.execute(sql: """
                DROP INDEX episodes_published;
                CREATE INDEX episodes_published ON episodes(publishedDate DESC);
                """)
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v37_search_index'")
            return db.changesCount
        }
        XCTAssertEqual(undone, 1)
    }

    /// Leaves a big library where the app looks for it. `Tools/bench` then launches the app itself.
    func testZLeaveALibraryForTheLaunch() async throws {
        let path = AppModel.defaultDatabasePath()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        let library = BigLibrary(usualCount: 170)
        let store = try Store(path: path)
        try await library.save(in: store, started: 2_000, queued: 50)
        let defaults = UserDefaults.standard
        defaults.set(ShellTab.queue.rawValue, forKey: "selectedTab")
        defaults.set(library.episodes[2][0].id.uuidString, forKey: "lastPlayingEpisodeID")
        defaults.synchronize()
    }

    // MARK: - Helpers

    private func makeModel(_ library: BigLibrary, started: Int = 0, queued: Int = 0) async throws -> AppModel {
        let model = AppModel(databasePath: AppModel.temporaryDatabasePath())
        try await library.save(in: try XCTUnwrap(model.readyStore), started: started, queued: queued)
        AppModel.current = model
        return model
    }

    @discardableResult
    private func show(_ view: some View) -> UIWindow? {
        window?.isHidden = true
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return nil }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        self.window = window
        return window
    }

    /// Opens a page, waits for its rows, then flicks down ten times without letting it come to rest.
    private func flick(_ name: String, _ view: some View) async throws {
        let opening = FrameWatch()
        let start = ContinuousClock.now
        let window = try XCTUnwrap(show(view))
        var list: UICollectionView?
        while list == nil, start.duration(to: .now) < .seconds(10) {
            try await Task.sleep(for: .milliseconds(5))
            list = window.lists.max { $0.contentSize.height < $1.contentSize.height }
            if let found = list, found.contentSize.height < window.bounds.height * 5 { list = nil }
        }
        Bench.report("\(name): rows on screen after", [Bench.milliseconds(start.duration(to: .now))],
                     note: String(format: "worst frame %.1f ms", opening.stop().worstWork))
        let page = try XCTUnwrap(list, "No long list on the page: \(window.lists.map { $0.contentSize })")
        try await Task.sleep(for: .seconds(1))

        let speed = 8_000.0, flickTime = 0.5, decay = 0.998
        let began = CACurrentMediaTime()
        let top = page.contentOffset.y
        var blank = 0
        let watch = FrameWatch()
        watch.onFrame = { now in
            let time = now - began
            let flicks = (time / flickTime).rounded(.down)
            func distance(_ time: Double) -> Double { speed * (1 - pow(decay, time * 1_000)) / (-1_000 * log(decay)) }
            let offset = flicks * distance(flickTime) + distance(time - flicks * flickTime)
            // What the last frame left on screen, before this one moves on.
            if !page.coversItsBounds { blank += 1 }
            page.contentOffset.y = min(top + offset, page.contentSize.height - page.bounds.height)
        }
        try await Task.sleep(for: .seconds(5))
        let frames = watch.stop()
        XCTAssertGreaterThan(page.contentOffset.y, top + 5_000, "The list never moved")
        Bench.line(String(
            format: "%@ | main thread per frame: median %.1f, p95 %.1f, worst %.1f ms | over 8.3 ms: %d, over 16.7 ms: %d of %d frames"
                + " | late frames: %d | blank frames: %d | %.0f pt",
            name, frames.percentile(0.5), frames.percentile(0.95), frames.worstWork, frames.count(over: 8.3), frames.count(over: 16.7),
            frames.works.count, frames.lateFrames, blank, page.contentOffset.y - top
        ))
    }

    private static func cover(side: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(bounds: bounds, format: format).jpegData(withCompressionQuality: 0.85) { context in
            for index in 0..<4_000 {
                UIColor(hue: CGFloat(index % 97) / 97, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
                let step = CGFloat(side) / 64
                context.fill(CGRect(x: CGFloat(index % 64) * step, y: CGFloat(index / 64) * step, width: step, height: step))
            }
        }
    }

    private static func memory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private static func writeTone(seconds: Int, to url: URL) throws {
        let rate = 44_100
        var data = Data()
        func text(_ field: String) { data.append(contentsOf: field.utf8) }
        func number<Value: FixedWidthInteger>(_ value: Value) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = rate * seconds * 2
        text("RIFF"); number(UInt32(36 + bytes)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(bytes))
        let samples = (0..<(rate * seconds)).map { Int16(3_000 * sin(Double($0) * 0.06)).littleEndian }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url)
    }
}

/// Follows the main thread from one frame to the next.
@MainActor
private final class FrameWatch: NSObject {
    struct Frames {
        /// Milliseconds the main thread was busy in each frame.
        var works: [Double] = []
        var worstGap = 0.0
        var lateFrames = 0

        var work: Double { works.reduce(0, +) }
        var worstWork: Double { works.max() ?? 0 }
        func count(over limit: Double) -> Int { works.count { $0 > limit } }
        func percentile(_ part: Double) -> Double {
            works.isEmpty ? 0 : works.sorted()[min(works.count - 1, Int(Double(works.count) * part))]
        }
    }

    var onFrame: ((CFTimeInterval) -> Void)?
    private var frames = Frames()
    private var link: CADisplayLink?
    private var lastWork = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    private var lastTime = CACurrentMediaTime()

    override init() {
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        record(frameTime: link.duration)
        onFrame?(lastTime)
    }

    private func record(frameTime: CFTimeInterval) {
        let work = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), time = CACurrentMediaTime()
        frames.works.append(Double(work - lastWork) / 1e6)
        frames.worstGap = max(frames.worstGap, (time - lastTime) * 1_000)
        if time - lastTime > frameTime * 1.5 { frames.lateFrames += 1 }
        (lastWork, lastTime) = (work, time)
    }

    func stop() -> Frames {
        record(frameTime: link?.duration ?? 1)
        link?.invalidate()
        link = nil
        return frames
    }
}

/// The app's own rows in a collection view with a diffable data source.
private struct CollectionPage: UIViewRepresentable {
    let items: [EpisodeListItem]
    let model: AppModel

    @MainActor final class Coordinator {
        var source: UICollectionViewDiffableDataSource<Int, UUID>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout.list(using: .init(appearance: .plain))
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.episode.id, $0) })
        let model = model
        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, UUID> { cell, _, id in
            guard let item = byID[id] else { return }
            cell.contentConfiguration = UIHostingConfiguration {
                EpisodeRow(style: .show, model: EpisodeRowModel(item: item, showTitle: "Show", showArtworkURL: nil, playback: model.playback),
                           onOpen: {}, trailing: { Image(systemName: "ellipsis") })
                    .environment(model)
            }
        }
        let source = UICollectionViewDiffableDataSource<Int, UUID>(collectionView: view) { view, index, id in
            view.dequeueConfiguredReusableCell(using: cell, for: index, item: id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(items.map(\.episode.id))
        source.apply(snapshot, animatingDifferences: false)
        context.coordinator.source = source
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {}
}

private extension UIView {
    var lists: [UICollectionView] { (self as? UICollectionView).map { [$0] } ?? subviews.flatMap { $0.lists } }
}

private extension UICollectionView {
    /// Whether rows reach from the top to the bottom, wherever the page has content.
    var coversItsBounds: Bool {
        let rows = visibleCells.map { $0.frame }.sorted { $0.minY < $1.minY }
        var reached = max(bounds.minY, rows.first.map { $0.minY <= bounds.minY + 1 ? bounds.minY : $0.minY } ?? .infinity)
        if reached > bounds.minY + 60 { return false }
        for row in rows where row.minY <= reached + 60 { reached = max(reached, row.maxY) }
        return reached >= min(bounds.maxY, contentSize.height) - 1
    }
}

private final class CoverStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var data = Data()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "art.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
