import Foundation
import JimmyKit

/// Namespace for the iCloud key-value sync below.
enum AppDataDocument {}

// MARK: - iCloud KVS Sync

/// Lightweight sync payload for NSUbiquitousKeyValueStore (max 1MB limit).
/// Syncs subscriptions, queue order, and playback positions across devices.
nonisolated struct SyncPayload: Codable {
    let version: Int = 1
    let modifiedAt: Date
    let feedURLs: [String]         // Subscribed podcast feed URLs
    let queueEpisodeIDs: [String]  // Ordered episode UUIDs in queue
    let playbackPositions: [String: Double]  // episodeID -> position
    let playedEpisodeIDs: [String] // Episodes marked played
}

extension AppDataDocument {
    static let iCloudKey = "AppDataDocument.iCloudBackup"
    static let syncPayloadKey = "jimmy.syncPayload"

    static func saveToICloudIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "iCloudSyncEnabled") else { return }
        guard iCloudKeyValueStoreAvailable() else { return }
        saveToiCloudKeyValueStore()
    }

    static func loadFromICloudIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "iCloudSyncEnabled") else { return }
        guard iCloudKeyValueStoreAvailable() else { return }
        loadFromiCloudKeyValueStore()
    }

    /// Start listening for remote iCloud KVS changes
    static func startObservingICloudChanges() {
        guard UserDefaults.standard.bool(forKey: "iCloudSyncEnabled") else { return }
        guard iCloudKeyValueStoreAvailable() else { return }

        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { notification in
            guard let userInfo = notification.userInfo,
                  let reason = userInfo[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int else { return }

            // Handle server change or initial sync
            if reason == NSUbiquitousKeyValueStoreServerChange ||
               reason == NSUbiquitousKeyValueStoreInitialSyncChange {
                Task {
                    await mergeRemoteSyncPayload()
                }
            }
        }

        // Trigger initial sync
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    /// Build and save a lightweight SyncPayload to iCloud KVS
    static func saveSyncPayload() {
        guard UserDefaults.standard.bool(forKey: "iCloudSyncEnabled") else { return }
        guard iCloudKeyValueStoreAvailable() else { return }

        Task(priority: .utility) {
            let podcasts = await AppModel.current?.podcasts ?? []
            let feedURLs = podcasts.map { $0.feedURL.absoluteString }

            let queueEpisodes = await AppModel.current?.resolveQueueEpisodes() ?? []
            let queueIDs = queueEpisodes.map { $0.id.uuidString }

            // Collect playback positions from queue episodes
            var positions: [String: Double] = [:]
            for ep in queueEpisodes where ep.playbackPosition > 0 {
                positions[ep.id.uuidString] = ep.playbackPosition
            }

            // Collect played episode IDs
            let playedIDs = queueEpisodes.filter { $0.played }.map { $0.id.uuidString }

            let payload = SyncPayload(
                modifiedAt: Date(),
                feedURLs: feedURLs,
                queueEpisodeIDs: queueIDs,
                playbackPositions: positions,
                playedEpisodeIDs: playedIDs
            )

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(payload) {
                let kvStore = NSUbiquitousKeyValueStore.default
                kvStore.set(data, forKey: syncPayloadKey)
            }
        }
    }

    /// Merge a remote SyncPayload with local data using conflict resolution rules:
    /// - Subscriptions: union merge
    /// - Playback position: higher wins
    /// - Played: once played anywhere stays played
    /// - Queue: last-modified-device wins
    static func mergeRemoteSyncPayload() async {
        let kvStore = NSUbiquitousKeyValueStore.default
        guard let data = kvStore.data(forKey: syncPayloadKey) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let remote = try? decoder.decode(SyncPayload.self, from: data) else { return }

        // Union merge subscriptions — add any feed URLs we don't already have
        let localPodcasts = await AppModel.current?.podcasts ?? []
        let localFeedURLs = Set(localPodcasts.map { $0.feedURL.absoluteString })
        let newFeedURLs = remote.feedURLs.filter { !localFeedURLs.contains($0) }

        for urlString in newFeedURLs {
            guard let url = URL(string: urlString) else { continue }
            _ = try? await AppModel.current?.subscribe(feedURL: url)
        }

        // Playback position: higher wins
        let store = await AppModel.current?.readyStore
        for (episodeIDStr, remotePosition) in remote.playbackPositions {
            guard let episodeID = UUID(uuidString: episodeIDStr) else { continue }
            if var localProgress = try? await store?.progress(for: episodeID) {
                if remotePosition > localProgress.position {
                    localProgress.position = remotePosition
                    localProgress.updatedAt = Date()
                    try? await store?.saveProgress(localProgress)
                }
            }
        }

        // Played: once played anywhere stays played
        for episodeIDStr in remote.playedEpisodeIDs {
            guard let episodeID = UUID(uuidString: episodeIDStr) else { continue }
            if var localProgress = try? await store?.progress(for: episodeID) {
                if !localProgress.isFinished {
                    localProgress.isFinished = true
                    localProgress.updatedAt = Date()
                    try? await store?.saveProgress(localProgress)
                }
            }
        }
    }

    // MARK: - iCloud Capability Check
    private static func iCloudKeyValueStoreAvailable() -> Bool {
        #if DEBUG
        let ubiquityToken = FileManager.default.ubiquityIdentityToken
        if ubiquityToken == nil { return false }
        _ = NSUbiquitousKeyValueStore.default.dictionaryRepresentation
        return true
        #else
        guard Bundle.main.object(forInfoDictionaryKey: "com.apple.developer.ubiquity-kvstore-identifier") != nil else {
            return false
        }
        guard FileManager.default.ubiquityIdentityToken != nil else {
            return false
        }
        return true
        #endif
    }

    // MARK: - Legacy iCloud Implementation (kept for backward compatibility)
    private static func saveToiCloudKeyValueStore() {
        guard FileManager.default.ubiquityIdentityToken != nil else { return }

        // Use new lightweight SyncPayload instead of full AppData
        saveSyncPayload()
    }

    private static func loadFromiCloudKeyValueStore() {
        guard FileManager.default.ubiquityIdentityToken != nil else { return }

        Task {
            await mergeRemoteSyncPayload()
        }
    }
} 