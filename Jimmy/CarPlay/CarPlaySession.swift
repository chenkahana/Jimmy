import CarPlay
import JimmyKit
import Observation
import os

/// One CarPlay connection: a Queue tab and a Library tab (Library pushes a show's episodes), with
/// the system Now Playing screen pushed after a tap plays something. Now Playing is never a tab or
/// the root. Everything here belongs to this connection; once `end()` runs, late fetches, pushes
/// and observation callbacks do nothing.
@MainActor
final class CarPlaySession: NSObject, CPTabBarTemplateDelegate {
    typealias EpisodeRow = AppModel.CarPlayEpisodeRow
    typealias PodcastRow = AppModel.CarPlayPodcastRow

    /// What a session reads from and writes to. `live` goes through `AppModel.current`, which
    /// `JimmyApp.init()` sets before any scene connects, so CarPlay never waits on the iPhone UI.
    struct DataSource {
        var queueRows: @MainActor () -> [EpisodeRow]
        var libraryRows: @MainActor () -> [PodcastRow]
        var episodeRows: @MainActor (UUID) async -> [EpisodeRow]
        /// The episode playing right now, or nil while paused or idle.
        var playingEpisodeID: @MainActor () -> UUID?
        /// Plays an episode. Returns whether that call installed a media item for it; the player
        /// naming the episode isn't enough, since it does so before finding a URL.
        var play: @MainActor (JimmyKit.Episode) async -> Bool

        static let live = DataSource(
            queueRows: { AppModel.current?.carPlayQueueRows ?? [] },
            libraryRows: { AppModel.current?.carPlayLibraryRows ?? [] },
            episodeRows: { await AppModel.current?.carPlayEpisodeRows(podcastID: $0) ?? [] },
            playingEpisodeID: {
                guard let playback = AppModel.current?.playback, playback.isPlaying else { return nil }
                return playback.currentEpisode?.id
            },
            play: { await AppModel.current?.play($0) ?? false }
        )
    }

    /// The vehicle's limits. Read once per connection; they don't change while connected.
    struct Limits {
        var listItems: Int
        var tabs: Int
        /// Audio apps may stack at most five templates, root included.
        var templateDepth = 5

        static var live: Limits {
            Limits(listItems: CPListTemplate.maximumItemCount, tabs: CPTabBarTemplate.maximumTabCount)
        }
    }

    let interfaceController: any CarPlayInterfaceControlling
    let queueTemplate: CPListTemplate
    let libraryTemplate: CPListTemplate
    private(set) var rootTemplate: CPTabBarTemplate?
    /// The tab on screen, as CarPlay last reported it through `CPTabBarTemplateDelegate`.
    private(set) var selectedTab: CPTemplate?
    private(set) var isActive = true
    private(set) var isRootInstalled = false

    private let source: DataSource
    private let limits: Limits
    private let nowPlayingTemplate: CPTemplate
    /// True while an episode list is loading or any push is in flight; only one at a time.
    private var isNavigating = false
    private var pushedEpisodeList: (template: CPListTemplate, rows: [EpisodeRow])?
    /// Counts tab changes, so a Library fetch is dropped once the driver left Library, even if they came back.
    private var tabChanges = 0
    private let playOrder: CarPlayPlayOrder

    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "CarPlay")

    init(
        interfaceController: any CarPlayInterfaceControlling,
        source: DataSource = .live,
        limits: Limits = .live,
        nowPlayingTemplate: CPTemplate = CPNowPlayingTemplate.shared,
        playOrder: CarPlayPlayOrder = CarPlayPlayOrder()
    ) {
        self.interfaceController = interfaceController
        self.source = source
        self.limits = limits
        self.nowPlayingTemplate = nowPlayingTemplate
        self.playOrder = playOrder
        queueTemplate = Self.tab(
            String(localized: "Queue"), symbol: "list.bullet",
            empty: String(localized: "Your queue is empty"), hint: String(localized: "Episodes you add on iPhone appear here.")
        )
        libraryTemplate = Self.tab(
            String(localized: "Library"), symbol: "square.stack",
            empty: String(localized: "No shows yet"), hint: String(localized: "Shows you follow on iPhone appear here.")
        )
        super.init()
        refreshQueue()
        refreshLibrary()
    }

    private static func tab(_ title: String, symbol: String, empty: String, hint: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabImage = UIImage(systemName: symbol)
        template.emptyViewTitleVariants = [empty]
        template.emptyViewSubtitleVariants = [hint]
        return template
    }

    /// Sends the tab bar to CarPlay as root before returning, so `didConnect` has set a root by the
    /// time it returns, as CarPlay requires. Refreshes, observation and navigation wait for CarPlay
    /// to report the root installed.
    func start() {
        guard isActive, rootTemplate == nil else { return }
        let tabs = Array([queueTemplate, libraryTemplate].prefix(max(limits.tabs, 1)))
        let root = CPTabBarTemplate(templates: tabs)
        root.delegate = self
        rootTemplate = root
        selectedTab = tabs.first
        interfaceController.installRoot(root) { [weak self] installed, error in
            self?.rootInstallFinished(installed: installed, error: error)
        }
    }

    /// CarPlay's answer to `start()`. After a failure, or an answer arriving after `end()`, the lists
    /// aren't refreshed or observed and nothing is pushed.
    private func rootInstallFinished(installed: Bool, error: (any Error)?) {
        guard installed else {
            let reason = error?.localizedDescription ?? "no error given"
            Self.logger.error("CarPlay rejected the root template: \(reason, privacy: .public)")
            return
        }
        guard isActive, !isRootInstalled else { return }
        isRootInstalled = true
        // The store may have published while the root was being installed.
        refreshQueue()
        refreshLibrary()
        observeQueueAndLibrary()
        observePlayback()
    }

    func end() {
        isActive = false
        pushedEpisodeList = nil
    }

    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        if selectedTemplate !== selectedTab { tabChanges += 1 }
        selectedTab = selectedTemplate
    }

    // MARK: - Library -> episodes

    /// Pushes `podcast`'s episodes. Returns false, without pushing, while another list or push is
    /// still in flight, after the session ended, or when the user left the Library tab during the
    /// fetch (even if they came back to it).
    @discardableResult
    func openEpisodes(of podcast: JimmyKit.Podcast) async -> Bool {
        guard isActive, isRootInstalled, !isNavigating else { return false }
        isNavigating = true
        defer { isNavigating = false }
        let tabChangesAtTap = tabChanges

        let rows = await source.episodeRows(podcast.id)
        guard isActive, let rootTemplate,
              interfaceController.topTemplate === rootTemplate,
              selectedTab === libraryTemplate, tabChanges == tabChangesAtTap,
              interfaceController.templates.count < limits.templateDepth else { return false }

        let template = CPListTemplate(title: podcast.title, sections: [section(for: rows)])
        template.emptyViewTitleVariants = [String(localized: "No episodes")]
        let pushed = (try? await interfaceController.pushTemplate(template, animated: true)) ?? false
        guard pushed, isActive else { return false }
        pushedEpisodeList = (template, rows)
        // Playback may have changed during the push, before the list was registered to follow it.
        refreshPushedEpisodeList()
        return true
    }

    // MARK: - Playing

    /// Plays `episode`, then shows Now Playing if this request installed a media item for it (the
    /// stream may still be buffering; Now Playing shows that itself). Taps are handled in order,
    /// across reconnects too (see `CarPlayPlayOrder`); a tap still waiting when a newer one arrives
    /// is skipped, so a burst of taps ends on the last one. Only the load waits its turn; Now Playing
    /// is pushed afterwards, if this is still the newest tap.
    func play(_ episode: JimmyKit.Episode) async {
        await requestPlay(episode).value
    }

    @discardableResult
    func requestPlay(_ episode: JimmyKit.Episode) -> Task<Void, Never> {
        // A late row callback on an ended connection must not take a turn, or it would mark a live
        // tap on the new connection as superseded.
        guard isActive else { return Task {} }
        let (load, isLatest) = playOrder.enqueue { [weak self] isLatest in
            // The session may have ended while this tap waited its turn.
            guard let self, self.isActive, isLatest() else { return false }
            return await self.source.play(episode)
        }
        // Outside the shared order, so a push CarPlay hasn't answered yet, maybe on a controller
        // that's gone, never holds up the next tap's load.
        return Task { [weak self] in
            guard await load.value, let self, self.isActive, isLatest() else { return }
            await self.showNowPlaying()
        }
    }

    private func showNowPlaying() async {
        guard isRootInstalled, !isNavigating,
              interfaceController.topTemplate !== nowPlayingTemplate,
              interfaceController.templates.count < limits.templateDepth else { return }
        isNavigating = true
        defer { isNavigating = false }
        do {
            _ = try await interfaceController.pushTemplate(nowPlayingTemplate, animated: true)
        } catch {
            Self.logger.error("CarPlay rejected Now Playing: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Templates

    private func refreshQueue() {
        queueTemplate.updateSections([section(for: source.queueRows())])
    }

    private func refreshLibrary() {
        let items = bounded(source.libraryRows()).map { row -> CPListItem in
            let item = CPListItem(text: row.title, detailText: row.subtitle)
            let podcast = row.podcast
            item.handler = { [weak self] _, completion in
                Task { @MainActor [weak self] in
                    await self?.openEpisodes(of: podcast)
                    completion()
                }
            }
            return item
        }
        libraryTemplate.updateSections([CPListSection(items: items)])
    }

    /// Updates the playing marker on the pushed episode list, or forgets it once the user went back.
    private func refreshPushedEpisodeList() {
        guard let pushedEpisodeList else { return }
        guard interfaceController.templates.contains(where: { $0 === pushedEpisodeList.template }) else {
            self.pushedEpisodeList = nil
            return
        }
        pushedEpisodeList.template.updateSections([section(for: pushedEpisodeList.rows)])
    }

    /// Episode rows, capped to the vehicle's list limit. Tapping one plays it.
    private func section(for rows: [EpisodeRow]) -> CPListSection {
        let playingID = source.playingEpisodeID()
        let items = bounded(rows).map { row -> CPListItem in
            let item = CPListItem(text: row.title, detailText: row.subtitle)
            item.isPlaying = row.episode.id == playingID
            let episode = row.episode
            item.handler = { [weak self] _, completion in
                Task { @MainActor [weak self] in
                    await self?.play(episode)
                    completion()
                }
            }
            return item
        }
        return CPListSection(items: items)
    }

    private func bounded<Row>(_ rows: [Row]) -> [Row] {
        Array(rows.prefix(max(limits.listItems, 0)))
    }

    // MARK: - Observation

    private func observeQueueAndLibrary() {
        guard isActive else { return }
        withObservationTracking {
            _ = source.queueRows()
            _ = source.libraryRows()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.refreshQueue()
                self.refreshLibrary()
                self.observeQueueAndLibrary()
            }
        }
    }

    private func observePlayback() {
        guard isActive else { return }
        withObservationTracking {
            _ = source.playingEpisodeID()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.refreshQueue()
                self.refreshPushedEpisodeList()
                self.observePlayback()
            }
        }
    }
}

/// Runs CarPlay loads one at a time, in tap order, so loads and their queue writes land in that
/// order. `CarPlayManager` shares one across connections, so a tap on a new connection waits for a
/// load the old one already handed to the player instead of racing it. Nothing here pauses or
/// cancels what's already playing.
@MainActor
final class CarPlayPlayOrder {
    private var latest = 0
    private var tail: Task<Bool, Never>?

    /// Runs `work` after every earlier request's `work` finished. Returns its result, and a check,
    /// also passed to `work`, for whether this is still the newest request.
    func enqueue(
        _ work: @escaping @MainActor (_ isLatest: @escaping @MainActor () -> Bool) async -> Bool
    ) -> (result: Task<Bool, Never>, isLatest: @MainActor () -> Bool) {
        latest += 1
        let request = latest
        let isLatest: @MainActor () -> Bool = { [weak self] in self?.latest == request }
        let previous = tail
        let task = Task {
            _ = await previous?.value
            return await work(isLatest)
        }
        tail = task
        return (task, isLatest)
    }
}
