import Foundation
import Combine
import os
@preconcurrency import BackgroundTasks
import Synchronization

/// Asks iOS to wake Jimmy for two independent opportunities to run the same feed pipeline.
/// The dates are earliest starts, not promises. iOS can defer or omit either launch.
@MainActor
final class BackgroundTaskManager: ObservableObject {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "BackgroundTaskManager")
    static let shared = BackgroundTaskManager()

    enum Kind: CaseIterable {
        case refresh, processing

        var identifier: String {
            switch self {
            case .refresh: "com.chenkahana.Jimmy.refresh"
            case .processing: "com.chenkahana.Jimmy.libraryIncrementalRefresh"
            }
        }

        var earliestDelay: TimeInterval {
            switch self {
            case .refresh: 15 * 60
            case .processing: 60 * 60
            }
        }

        var budget: Duration {
            switch self {
            case .refresh: .seconds(25)
            case .processing: .seconds(4 * 60)
            }
        }
    }

    @Published var lastBackgroundRefresh: Date?
    @Published var backgroundRefreshCount: Int = 0
    private var backgroundTasksRegistered = false
    private var checkingRequests = false

    private init() {}

    /// iOS needs these registrations during app launch, including launches solely to refresh.
    func registerBackgroundTasks() {
        guard !backgroundTasksRegistered else { return }
        for kind in Kind.allCases {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: kind.identifier, using: .main) { task in
                self.handle(task, kind: kind)
            }
        }
        backgroundTasksRegistered = true
    }

    func scheduleMissingRequests() async {
        await scheduleMissingRequests(
            pendingIdentifiers: {
                let pending = await BGTaskScheduler.shared.pendingTaskRequests()
                return Set(pending.map(\.identifier))
            },
            submit: { schedule($0) }
        )
    }

    /// Keep scheduler policy testable without a real or simulated OS scheduling service.
    func scheduleMissingRequests(
        pendingIdentifiers: () async -> Set<String>,
        submit: (Kind) -> Void
    ) async {
        guard !checkingRequests else { return }
        checkingRequests = true
        defer { checkingRequests = false }

        // Resubmitting a pending identifier replaces it, pushing out its earliest date.
        let existing = await pendingIdentifiers()
        for kind in Kind.allCases where !existing.contains(kind.identifier) {
            submit(kind)
        }
    }

    private func schedule(_ kind: Kind) {
        let request: BGTaskRequest
        switch kind {
        case .refresh:
            request = BGAppRefreshTaskRequest(identifier: kind.identifier)
        case .processing:
            let processing = BGProcessingTaskRequest(identifier: kind.identifier)
            processing.requiresNetworkConnectivity = true
            processing.requiresExternalPower = false
            request = processing
        }
        request.earliestBeginDate = Date(timeIntervalSinceNow: kind.earliestDelay)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.logger.error("Background scheduling failed: \(error.localizedDescription)")
        }
    }

    private func handle(_ task: BGTask, kind: Kind) {
        let completion = BackgroundRefreshCompletion()
        let worker = Task { [self] in
            let success = await runWithBudget(kind.budget, model: AppModel.current)
            if completion.claim() {
                task.setTaskCompleted(success: success && !Task.isCancelled)
            }
        }
        // Expiration runs on a system queue. Mark completion exactly once, even if
        // expiration and the last feed finish at the same time.
        task.expirationHandler = { @Sendable in
            worker.cancel()
            if completion.claim() { task.setTaskCompleted(success: false) }
        }
        // Each granted task consumes its pending request. Keep another one queued.
        Task { await scheduleMissingRequests() }
    }

    private func runWithBudget(_ budget: Duration, model: AppModel?) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await self.performRefresh(model: model) }
            group.addTask {
                do { try await Task.sleep(for: budget) } catch { return false }
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result && !Task.isCancelled
        }
    }

    private func performRefresh(model: AppModel?) async -> Bool {
        guard let model, let store = model.readyStore, !Task.isCancelled else { return false }
        let feedCount = (try? await store.subscriptionsForRefresh().count) ?? 0
        let episodesBefore = (try? await store.episodeCount(matching: .recentlyAdded)) ?? 0
        let completed = await model.refreshAll()
        let episodesAfter = (try? await store.episodeCount(matching: .recentlyAdded)) ?? 0
        Self.logger.info("Background refresh fetched \(feedCount) feeds - \(episodesAfter - episodesBefore) new episodes, \(episodesAfter) episodes in library")
        guard completed && !Task.isCancelled else { return false }
        lastBackgroundRefresh = Date()
        backgroundRefreshCount += 1
        Self.logger.info("Background refresh completed")
        return true
    }

    /// Simulators cannot launch BGTaskScheduler. This runs the same budget and refresh
    /// operation for integration tests without claiming that iOS granted a wake.
    @discardableResult
    func performImmediateRefresh(model: AppModel? = AppModel.current) async -> Bool {
        await runWithBudget(Kind.refresh.budget, model: model)
    }
}

nonisolated final class BackgroundRefreshCompletion: Sendable {
    private let didComplete = Mutex(false)

    func claim() -> Bool {
        didComplete.withLock { state in
            guard !state else { return false }
            state = true
            return true
        }
    }
}
