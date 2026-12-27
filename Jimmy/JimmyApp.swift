import SwiftUI
import os.log
import UIKit
import TipKit

/// Forwards the background `URLSession` continuation UIKit hands the app (e.g. after it was
/// killed while a background download was still running) to `Downloads`, so its queued
/// `URLSessionDownloadDelegate` callbacks get delivered and the finished download gets saved.
final class JimmyAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard let downloads = AppModel.current?.downloads else {
            completionHandler()
            return
        }
        downloads.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
    }

    /// A phone-size screen, the folded iPhone Duo's included, stays in portrait; the open Duo rotates.
    /// Measured in the screen's fixed (upright) space, so the answer doesn't change as it turns.
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        guard let screen = window?.windowScene?.screen else { return .portrait }
        return screen.fixedCoordinateSpace.bounds.width < 600 ? .portrait : .all
    }
}

/// Main app entry point with optimized initialization
@main
struct JimmyApp: App {
    // MARK: - App State
    @UIApplicationDelegateAdaptor(JimmyAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var appModel: AppModel
    @State private var themeStore: JimmyThemeStore
    /// A link opened while the store couldn't be opened, handled once it can.
    @State private var linkWaitingForStore: URL?
    private let showsPerformanceHUD = ProcessInfo.processInfo.environment["JIMMY_SHOW_PERF_HUD"] == "1"
    private let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    // MARK: - Logging
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "JimmyApp")

    init() {
        #if DEBUG
        LaunchTimeline.mark("init")
        defer { LaunchTimeline.mark("init-done") }
        #endif
        let initialThemeStore = JimmyThemeStore()
        #if DEBUG
        if let choice = ThemePreviewFixture.launchPreview { initialThemeStore.showPreview(choice) }
        if let custom = ThemePreviewFixture.queueCustomPreview(using: initialThemeStore.presets) {
            initialThemeStore.showPreview(custom)
        }
        #endif
        _themeStore = State(initialValue: initialThemeStore)
        let isDemoLibrary = DemoLibrary.isRequested()
        let databasePath = AppModel.launchDatabasePath(isRunningUnitTests: isRunningUnitTests)
        let model = AppModel(
            databasePath: databasePath,
            // Demo-library screenshots start from an empty store seeded over the network (see
            // below), never from whatever legacy data happens to be on disk.
            legacyInput: (isRunningUnitTests || isDemoLibrary) ? { nil } : { AppModel.legacyInputFromDisk() }
        )
        #if DEBUG
        LaunchTimeline.mark("store-open")
        #endif
        _appModel = State(initialValue: model)
        AppModel.current = model
        JimmyDesign.Typography.applyToSystemBars()

        // BGTaskScheduler only accepts registrations before launch finishes, so this can't wait
        // for a launch-failure retry; the handlers' `refreshAll()` does nothing until the store opens.
        if !isRunningUnitTests {
            BackgroundTaskManager.shared.registerBackgroundTasks()
        }

        startOldServicesIfReady(model)

        if isDemoLibrary {
            Task {
                #if DEBUG
                if ThemePreviewFixture.isRequested {
                    do { try await ThemePreviewFixture.seed(into: model) }
                    catch { assertionFailure("Theme fixture could not seed: \(error)") }
                    DemoLibrary.navigateToScreenshotRouteIfRequested()
                    return
                }
                #endif
                await DemoLibrary.seed(into: model)
                await DemoLibrary.navigateToScreenshotRouteIfRequested()
            }
        }
    }

    /// Everything `init()` used to do unconditionally — skipped while the store failed to open,
    /// so the old services never touch a database `AppModel` couldn't make sense of. Called again
    /// after a launch-failure retry succeeds (`init()` itself only ever runs once).
    private func startOldServicesIfReady(_ model: AppModel) {
        guard case .ready = model.launchState else { return }

        if !isRunningUnitTests {
            configureTips()

            // Collect crash/hang diagnostics via MetricKit
            MetricsSubscriber.shared.start()
        }

        // Load playback preferences before restoring the last episode, including the default on first launch.
        _ = SettingsViewModel.shared

        // Restore whatever was last playing (paused).
        // Skipped for `-demoLibrary`: `DemoLibrary.seed(into:)` drives `model.playback` itself,
        // and refreshing podcasts that were just subscribed to would only race it.
        if !isRunningUnitTests {
            Task {
                let podcastCount = (try? await model.readyStore?.podcasts().count) ?? 0
                Onboarding.shared.presentIfNeeded(podcastCount: podcastCount)
            }

            // Discover loads in the background, so the tab is ready by the time it's opened.
            Task(priority: .utility) { await DiscoveryViewModel.shared.prefetch() }
        }

        if !isRunningUnitTests && !DemoLibrary.isRequested() {
            Task {
                await model.restoreLastEpisodeIfEnabled()
                if SettingsViewModel.shared.iCloudSyncEnabled { model.cloudSync.start() }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch appModel.launchState {
                case .ready:
                    readyContent
                case .failed(let failure):
                    LaunchFailureView(
                        message: failure.message,
                        onRetry: {
                            appModel.retry()
                            startOldServicesIfReady(appModel)
                        },
                        onResetLibrary: {
                            appModel.resetLibrary()
                            startOldServicesIfReady(appModel)
                        }
                    )
                }
            }
            .onOpenURL { url in
                if case .ready = appModel.launchState { handleURL(url) } else { linkWaitingForStore = url }
            }
            .font(.jimmy(.body))
            .environment(appModel)
            .environment(themeStore)
            #if DEBUG
            // Keep the separate Queue fixture deterministic when Theme is set to System.
            .jimmyThemeScope(themeStore.active, fallbackColorScheme: queueFixtureColorScheme)
            #else
            .jimmyThemeScope(themeStore.active)
            #endif
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChange(to: newPhase)
        }
    }

    #if DEBUG
    private var queueFixtureColorScheme: ColorScheme? {
        let environment = ProcessInfo.processInfo.environment
        guard DemoLibrary.isRequested(), let fixture = environment["JIMMY_DEMO_FIXTURE"],
              ["playback-queue-active", "playback-queue-layout"].contains(fixture) else { return nil }
        return environment["JIMMY_DEMO_COLOR_SCHEME"] == "light" ? .light : .dark
    }
    #endif

    @ViewBuilder
    private var readyContent: some View {
        ZStack {
            AppShell()

            #if DEBUG
            if showsPerformanceHUD {
                PerformanceDebugOverlay()
            }
            #endif
        }
        .environment(ShellStore.shared)
        .environment(InteractionLatencyTracker.shared)
        .onAppear {
            if !isRunningUnitTests {
                initializeServices()
            }
            if let url = linkWaitingForStore {
                linkWaitingForStore = nil
                handleURL(url)
            }
        }
        .task(id: scenePhase) {
            await refreshWhileActive()
        }
        .task(id: scenePhase, priority: .utility) {
            await updateFeedPriorityHintsWhileActive()
        }
    }
    
    // MARK: - Initialization

    private func configureTips() {
        // Screenshots for the README show the screens, not first-run tips.
        if ProcessInfo.processInfo.environment["JIMMY_SCREENSHOT_ROUTE"] != nil {
            Tips.hideAllTipsForTesting()
        }
        do {
            try Tips.configure([
                .displayFrequency(.daily),
                .datastoreLocation(.applicationDefault)
            ])
        } catch {
            Self.logger.error("TipKit configuration failed: \(error.localizedDescription)")
        }
    }

    private func initializeServices() {
        let startTime = CFAbsoluteTimeGetCurrent()

        let criticalElapsed = CFAbsoluteTimeGetCurrent() - startTime
        Self.logger.info("Critical services initialized in \(String(format: "%.3f", criticalElapsed))s")

        // Background initialization for non-critical services
        // These will initialize lazily when first accessed
        Task(priority: .background) {
            let bgStart = CFAbsoluteTimeGetCurrent()
            
            // Network (needed for data fetching, but not blocking UI)
            _ = UnifiedNetworkService.shared

            let bgElapsed = CFAbsoluteTimeGetCurrent() - bgStart
            Self.logger.info("Background services initialized in \(String(format: "%.3f", bgElapsed))s")
        }
    }
    
    // MARK: - Scene Phase Handling

    @MainActor
    private final class ForegroundRefreshClock {
        static let shared = ForegroundRefreshClock()
        var next: ContinuousClock.Instant?
    }

    @MainActor
    private func refreshWhileActive() async {
        guard scenePhase == .active, !isRunningUnitTests, !DemoLibrary.isRequested() else { return }
        let clock = ContinuousClock()
        let schedule = ForegroundRefreshClock.shared
        while !Task.isCancelled {
            if let next = schedule.next, next > clock.now {
                do { try await clock.sleep(until: next) } catch { return }
            }
            guard !Task.isCancelled else { return }
            _ = await appModel.refreshAll()
            guard !Task.isCancelled else { return }
            schedule.next = clock.now.advanced(by: .seconds(5 * 60))
        }
    }

    /// Separate scene task. Fetch can launch concurrently or finish before this task starts.
    @MainActor
    private func updateFeedPriorityHintsWhileActive() async {
        guard scenePhase == .active, !isRunningUnitTests, !DemoLibrary.isRequested() else { return }
        // Avoid contending with first launch, screen setup, or the first refresh.
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
        while !Task.isCancelled {
            if let store = appModel.readyStore {
                await appModel.feedPriorityHintUpdater.updateIfDue(store: store)
            }
            do { try await Task.sleep(for: .seconds(60 * 60)) } catch { return }
        }
    }

    private func handleScenePhaseChange(to newPhase: ScenePhase) {
        guard !isRunningUnitTests else { return }
        switch newPhase {
        case .background:
            appModel.flushPlaybackForBackground()
            // Hand fresh-episode fetching to the system: a frequent app-refresh task plus a
            // deeper processing pass. Scheduled only here (and re-scheduled by the handlers)
            // so foregrounding never pushes the pending dates out.
            Task(priority: .background) {
                await BackgroundTaskManager.shared.scheduleMissingRequests()
            }
            #if DEBUG
            // CI proof hook (.github/workflows/background-refresh-proof.yml): BGTaskScheduler is
            // unavailable on the simulator (submit throws `.unavailable` and the lldb
            // `_simulateLaunch…` debug functions are device-only), so this runs the same
            // refresh operations the task handler would, while the app is backgrounded.
            if ProcessInfo.processInfo.arguments.contains("-simulateBackgroundRefresh") {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await BackgroundTaskManager.shared.performImmediateRefresh()
                }
            }
            #endif
        case .active:
            appModel.cloudSync.appBecameActive()
        default:
            break
        }
    }
    
    // MARK: - URL Handling
    
    private func handleURL(_ url: URL) {
        // The shortcut's hand-off always answers on screen: progress when it sent shows, a plain
        // "nothing came through" when it sent none.
        if Onboarding.isImportLink(url) {
            ShellStore.shared.presentImport(text: Onboarding.importText(from: url) ?? "")
            return
        }

        // Try deep link router first
        if let deepLink = DeepLinkRouter.shared.parse(url: url) {
            Task { @MainActor in
                DeepLinkRouter.shared.navigate(to: deepLink)
            }
            return
        }

        // Fallback: handle file imports
        Task {
            if url.isFileURL, Onboarding.isImportFile(url) {
                Onboarding.shared.present(files: [url])
            } else if url.isFileURL {
                await LocalAudioImporter.shared.handleSharedFile(from: url)
            }
        }
    }
    
    // MARK: - Dark Mode Setup
    

}
