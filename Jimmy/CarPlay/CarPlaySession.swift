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
    private var playRequest = 0
    private var playTask: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "CarPlay")

    init(
        interfaceController: any CarPlayInterfaceControlling,
        source: DataSource = .live,
        limits: Limits = .live,
        nowPlayingTemplate: CPTemplate = CPNowPlayingTemplate.shared
    ) {
        self.interfaceController = interfaceController
        self.source = source
        self.limits = limits
        self.nowPlayingTemplate = nowPlayingTemplate
        queueTemplate = Self.tab(
            "Queue", symbol: "list.bullet",
            empty: "Your queue is empty", hint: "Episodes you add on iPhone appear here."
        )
        libraryTemplate = Self.tab(
            "Library", symbol: "square.stack",
            empty: "No shows yet", hint: "Shows you follow on iPhone appear here."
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

    /// Installs the tab bar as root. Refreshes and observation only start once CarPlay accepted it.
    func start() async {
        guard isActive else { return }
        let tabs = Array([queueTemplate, libraryTemplate].prefix(max(limits.tabs, 1)))
        let root = CPTabBarTemplate(templates: tabs)
        root.delegate = self
        rootTemplate = root
        selectedTab = tabs.first
        let installed: Bool
        do {
            installed = try await interfaceController.setRootTemplate(root, animated: false)
        } catch {
            Self.logger.error("CarPlay rejected the root template: \(error.localizedDescription, privacy: .public)")
            installed = false
        }
        guard isActive, installed else { return }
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
        selectedTab = selectedTemplate
    }

    // MARK: - Library -> episodes

    /// Pushes `podcast`'s episodes. Returns false, without pushing, while another list or push is
    /// still in flight, after the session ended, or when the user left the Library tab during the fetch.
    @discardableResult
    func openEpisodes(of podcast: JimmyKit.Podcast) async -> Bool {
        guard isActive, isRootInstalled, !isNavigating else { return false }
        isNavigating = true
        defer { isNavigating = false }

        let rows = await source.episodeRows(podcast.id)
        guard isActive, let rootTemplate,
              interfaceController.topTemplate === rootTemplate,
              selectedTab === libraryTemplate,
              interfaceController.templates.count < limits.templateDepth else { return false }

        let template = CPListTemplate(title: podcast.title, sections: [section(for: rows)])
        template.emptyViewTitleVariants = ["No episodes"]
        let pushed = (try? await interfaceController.pushTemplate(template, animated: true)) ?? false
        guard pushed, isActive else { return false }
        pushedEpisodeList = (template, rows)
        return true
    }

    // MARK: - Playing

    /// Plays `episode`, then shows Now Playing if this request installed a media item for it (the
    /// stream may still be buffering; Now Playing shows that itself). Taps are handled
    /// in order; a tap still waiting when a newer one arrives is skipped, so a burst of taps ends
    /// on the last one.
    func play(_ episode: JimmyKit.Episode) async {
        await requestPlay(episode).value
    }

    @discardableResult
    func requestPlay(_ episode: JimmyKit.Episode) -> Task<Void, Never> {
        playRequest += 1
        let request = playRequest
        let previous = playTask
        let task = Task { [weak self] in
            await previous?.value
            guard let self, self.isActive, request == self.playRequest else { return }
            let installed = await self.source.play(episode)
            guard installed, self.isActive, request == self.playRequest else { return }
            await self.showNowPlaying()
        }
        playTask = task
        return task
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
