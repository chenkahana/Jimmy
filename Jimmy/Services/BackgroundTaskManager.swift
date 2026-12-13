import Foundation
import os
@preconcurrency import BackgroundTasks // BGTask isn't annotated Sendable, but expirationHandler runs off the main actor and must capture it.
import Synchronization
import UIKit

/// Manages background tasks for podcast refresh operations
/// Replaces Timer-based refresh with BGTaskScheduler for better iOS integration
@MainActor
class BackgroundTaskManager: ObservableObject {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "BackgroundTaskManager")
    static let shared = BackgroundTaskManager()

    // MARK: - Configuration

    private struct Config {
        static let backgroundRefreshIdentifier = "com.chenkahana.Jimmy.refresh"
        static let libraryIncrementalRefreshIdentifier = "com.chenkahana.Jimmy.libraryIncrementalRefresh"
        /// `earliestBeginDate` is only a hint: iOS coalesces background refreshes and picks the
        /// real cadence from usage patterns, battery, and network. 15 minutes is the most
        /// frequent hint the scheduler meaningfully honors — as often as iOS reasonably permits.
        static let refreshInterval: TimeInterval = 15 * 60
        /// The heavier processing pass runs when the system grants more time (often while
        /// charging or on Wi-Fi), so it asks for an hourly slot instead.
        static let processingInterval: TimeInterval = 60 * 60
        /// BGAppRefreshTask typically allows ~30s of wall time; stop starting new work before
        /// that so the task can finish cleanly instead of being expired.
        static let maxBackgroundTime: TimeInterval = 25
        /// BGProcessingTask grants minutes, not seconds, so the deep pass gets a longer budget.
        static let maxProcessingTime: TimeInterval = 4 * 60
    }

    // MARK: - Properties

    @Published var lastBackgroundRefresh: Date?
    @Published var backgroundRefreshCount: Int = 0

    // Track if background tasks are already registered to prevent re-registration
    private var backgroundTasksRegistered = false

    // MARK: - Initialization

    private init() {
        // Don't register background tasks here - they must be registered during app init
        // registerBackgroundTasks() will be called from JimmyApp.init()
    }

    // MARK: - Public Interface

    /// Register background task handlers
    func registerBackgroundTasks() {
        guard !backgroundTasksRegistered else {
            return
        }

        // Register background app refresh
        // `.main`: the handlers call into this main-actor class.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Config.backgroundRefreshIdentifier, using: .main) { task in
            self.handleBackgroundRefresh(task: task as! BGAppRefreshTask)
        }

        // Register the deeper library refresh as a processing task: the system runs it with a
        // much larger time budget (frequently while charging), which suits a full feed sweep.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Config.libraryIncrementalRefreshIdentifier, using: .main) { task in
            self.handleLibraryIncrementalRefresh(task: task as! BGProcessingTask)
        }

        backgroundTasksRegistered = true
    }

    /// Schedule the next background refresh. A pending request with the same identifier is
    /// replaced, so this is only called when the app goes to background (and from the task
    /// handler itself) — re-submitting on every foreground would push the date out forever.
    func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Config.backgroundRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Config.refreshInterval)

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Most commonly: Background App Refresh is off for Jimmy in Settings.
            Self.logger.error("Background refresh scheduling failed: \(error.localizedDescription)")
        }
    }

    /// Schedule the next library processing refresh for full feed sweeps
    func scheduleLibraryProcessingRefresh() {
        let request = BGProcessingTaskRequest(identifier: Config.libraryIncrementalRefreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Config.processingInterval)
        request.requiresNetworkConnectivity = true
        // Not power-gated: refreshing feeds is cheap enough to run on battery.
        request.requiresExternalPower = false

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.logger.error("Library processing refresh scheduling failed: \(error.localizedDescription)")
        }
    }

    /// Cancel scheduled background refresh
    func cancelBackgroundRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Config.backgroundRefreshIdentifier)
    }

    /// Cancel library processing refresh
    func cancelLibraryProcessingRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Config.libraryIncrementalRefreshIdentifier)
    }

    /// Force immediate background refresh (for testing)
    func performImmediateRefresh() {
        Task {
            await performBackgroundRefreshOperations()
        }
    }

    // MARK: - Private Methods

    private func handleBackgroundRefresh(task: BGAppRefreshTask) {
        Self.logger.info("Background refresh task fired")

        // Schedule the next refresh immediately, so the chain survives a failure below.
        scheduleBackgroundRefresh()

        // PERF-08: Create budget tracker for this background session
        let budgetTracker = BackgroundBudgetTracker(maxTime: Config.maxBackgroundTime)

        // Set expiration handler
        // The scheduler calls this on its own queue, so it must not be main-actor isolated.
        task.expirationHandler = { @Sendable [budgetTracker] in
            budgetTracker.markExpired()
            task.setTaskCompleted(success: false)
        }

        // Perform the refresh operations with budget tracking
        Task {
            let success = await performBackgroundRefreshOperations(budgetTracker: budgetTracker)

            await MainActor.run { [weak self] in
                self?.lastBackgroundRefresh = Date()
                self?.backgroundRefreshCount += 1
            }

            task.setTaskCompleted(success: success)
        }
    }

    private func performBackgroundRefreshOperations(budgetTracker: BackgroundBudgetTracker? = nil) async -> Bool {
        let tracker = budgetTracker ?? BackgroundBudgetTracker(maxTime: Config.maxBackgroundTime)

        // PERF-08: Check budget before each operation
        guard tracker.hasRemainingBudget else {
            Self.logger.warning("Background budget exhausted before starting")
            return false
        }

        // Same code path as a foreground refresh: fetch every subscribed feed, apply the
        // outcomes, and auto-add new episodes to the queue where the show opts in.
        let model = AppModel.current
        let feedCount = await model?.podcasts.count ?? 0
        let episodesBefore = (try? await model?.readyStore?.allEpisodes().count) ?? 0
        await model?.refreshAll()
        let episodesAfter = (try? await model?.readyStore?.allEpisodes().count) ?? 0
        Self.logger.info("Background refresh fetched \(feedCount) feeds - \(episodesAfter - episodesBefore) new episodes, \(episodesAfter) episodes in library")

        // PERF-08: Log budget usage
        let usage = tracker.budgetUsage
        let usagePct = String(format: "%.1f", usage * 100)
        Self.logger.info("Background refresh completed - Budget used: \(usagePct)%")

        // The refresh runs to completion once started; report whether we finished inside the
        // budget so iOS can learn this task fits its slot.
        guard tracker.hasRemainingBudget else {
            Self.logger.warning("Background budget exhausted during refresh")
            return false
        }

        return true
    }

    /// Handle the deeper library refresh (processing task)
    private func handleLibraryIncrementalRefresh(task: BGProcessingTask) {
        Self.logger.info("Library processing task fired")

        // Schedule the next refresh
        scheduleLibraryProcessingRefresh()

        let budgetTracker = BackgroundBudgetTracker(maxTime: Config.maxProcessingTime)

        // Set expiration handler
        task.expirationHandler = { @Sendable [budgetTracker] in
            budgetTracker.markExpired()
            task.setTaskCompleted(success: false)
        }

        // Perform the refresh
        Task {
            await AppModel.current?.refreshAll()
            let success = budgetTracker.hasRemainingBudget

            await MainActor.run { [weak self] in
                self?.lastBackgroundRefresh = Date()
                self?.backgroundRefreshCount += 1
            }

            task.setTaskCompleted(success: success)
        }
    }
}

// MARK: - PERF-08: Background Budget Tracker

/// Tracks remaining background execution time budget
/// iOS gives limited time for background tasks - this helps prioritize operations
nonisolated final class BackgroundBudgetTracker: Sendable {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "BackgroundBudgetTracker")
    private let startTime: Date
    private let maxTime: TimeInterval
    private let isExpired = Mutex(false)

    /// Reserve some time for cleanup operations
    private let reservedTime: TimeInterval = 2.0

    init(maxTime: TimeInterval) {
        self.startTime = Date()
        self.maxTime = maxTime
    }

    /// Time elapsed since budget tracking started
    var elapsedTime: TimeInterval {
        Date().timeIntervalSince(startTime)
    }

    /// Time remaining in the budget (accounting for reserved cleanup time)
    var remainingTime: TimeInterval {
        max(0, maxTime - elapsedTime - reservedTime)
    }

    /// Whether there's still budget available for operations
    var hasRemainingBudget: Bool {
        !isExpired.withLock { $0 } && remainingTime > 0
    }

    /// Percentage of budget used (0.0 to 1.0)
    var budgetUsage: Double {
        min(1.0, elapsedTime / maxTime)
    }

    /// Mark the budget as expired (called when iOS signals expiration)
    func markExpired() {
        isExpired.withLock { $0 = true }
        let elapsedFormatted = String(format: "%.1f", elapsedTime)
        Self.logger.warning("Background budget expired by iOS after \(elapsedFormatted)s")
    }

    /// Check if there's enough time for an operation with estimated duration
    func canPerformOperation(estimatedDuration: TimeInterval) -> Bool {
        remainingTime >= estimatedDuration
    }

    /// Get a description of current budget status
    var statusDescription: String {
        if isExpired.withLock({ $0 }) {
            return "Expired (iOS terminated)"
        } else if hasRemainingBudget {
            return "Active - \(String(format: "%.1f", remainingTime))s remaining"
        } else {
            return "Exhausted"
        }
    }
}

// MARK: - Debug Helpers

#if DEBUG
extension BackgroundTaskManager {
    /// Test background refresh in simulator
    func simulateBackgroundRefresh() {
        Task {
            await performBackgroundRefreshOperations()
        }
    }
}
#endif
