import Foundation
import Combine
import UIKit
import os

/// Unified Network Service
/// Consolidates network operations into a single, robust service.
/// Implements "Never Fail" philosophy with global retry logic and smart caching.
final class UnifiedNetworkService: ObservableObject {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "UnifiedNetworkService")
    static let shared = UnifiedNetworkService()
    
    // MARK: - Sub-Managers
    
    let requestManager: RequestManager
    let responseManager: ResponseManager
    let cacheManager: NetworkCacheManager
    let diagnosticManager: DiagnosticManager
    
    // MARK: - Request Deduplication
    
    private let deduplicator = RequestDeduplicator()
    
    // MARK: - Initialization
    
    private init() {
        self.cacheManager = NetworkCacheManager()
        self.diagnosticManager = DiagnosticManager()
        self.requestManager = RequestManager(diagnosticManager: diagnosticManager)
        self.responseManager = ResponseManager()
        
        Self.logger.info("UnifiedNetworkService initialized")
    }
    
    // MARK: - Data
    
    func fetchData(from url: URL, timeout: TimeInterval) async throws -> Data {
        return try await deduplicator.deduplicate(url: url) { [requestManager] in
            try await requestManager.performRequest(url: url, timeout: timeout)
        }
    }
    
    func postData(url: URL, body: Data, contentType: String) async throws -> Data {
        return try await requestManager.performPostRequest(url: url, body: body, contentType: contentType)
    }
    
    func isReachable(url: URL) async -> Bool {
        do {
            _ = try await requestManager.performHeadRequest(url: url)
            return true
        } catch {
            return false
        }
    }
    
    // MARK: - Public API (Legacy / Convenience)
    
    /// Simple fetch data by URL (convenience method)
    func fetchData(url: URL) async throws -> Data {
        return try await deduplicator.deduplicate(url: url) { [requestManager] in
            try await requestManager.performRequest(url: url)
        }
    }
    
    /// Perform HEAD request to check headers without downloading body
    func performHeadRequest(url: URL) async throws -> HTTPURLResponse {
        let response = try await requestManager.performHeadRequest(url: url)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return httpResponse
    }
    
    /// Validate a feed URL with a quick HEAD request
    func validateFeedURL(_ url: URL) async throws {
        try await requestManager.validateFeedURL(url)
    }
    
    /// Get latest episode date from feed URL headers
    func getLatestEpisodeDate(for url: URL) async -> Date? {
        return await requestManager.getLatestEpisodeDate(for: url)
    }
    
    /// Fetch data with automatic retry and caching
    func fetchData(from url: URL, cachePolicy: CachePolicy = .returnCacheDataElseLoad) async throws -> Data {
        // 1. Check Cache
        if let cachedData = await cacheManager.getData(for: url, policy: cachePolicy) {
            return cachedData
        }
        
        // 2. Perform Request with Retry (through deduplicator)
        do {
            let data = try await deduplicator.deduplicate(url: url) { [requestManager] in
                try await requestManager.performRequest(url: url)
            }
            
            // 3. Cache Response
            await cacheManager.saveData(data, for: url)
            
            return data
        } catch {
            // 4. Fallback to stale cache if allowed
            if cachePolicy == .returnCacheDataDontLoad {
                throw error
            }
            
            if let staleData = await cacheManager.getStaleData(for: url) {
                return staleData
            }
            
            throw error
        }
    }
    
    /// Fetch and decode object
    func fetch<T: Decodable>(_ type: T.Type, from url: URL, cachePolicy: CachePolicy = .returnCacheDataElseLoad) async throws -> T {
        let data = try await fetchData(from: url, cachePolicy: cachePolicy)
        return try responseManager.decode(data, as: type)
    }
}

// MARK: - Supporting Types

nonisolated enum CachePolicy {
    case returnCacheDataElseLoad
    case returnCacheDataDontLoad
    case reloadIgnoringLocalCacheData
}

// MARK: - Managers (Internal)

/// Manages network requests with retry logic
final class RequestManager {
    private let session: URLSession
    private let diagnosticManager: DiagnosticManager
    
    init(diagnosticManager: DiagnosticManager) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = true
        config.httpAdditionalHeaders = ["User-Agent": "Jimmy/2.0 (iOS Podcast Client)"]
        self.session = URLSession(configuration: config)
        self.diagnosticManager = diagnosticManager
    }
    
    func performRequest(url: URL, retryCount: Int = 3, timeout: TimeInterval = 30) async throws -> Data {
        // PERF-05: Check host circuit breaker before making request
        try await HostCircuitBreaker.shared.checkHost(url: url)
        
        var attempts = 0
        
        while attempts < retryCount {
            do {
                attempts += 1
                let request = URLRequest(url: url, timeoutInterval: timeout)
                
                let (data, response) = try await session.data(for: request)
                
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                
                guard (200...299).contains(httpResponse.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                
                diagnosticManager.logSuccess(url: url)
                
                // PERF-05: Record success for host circuit breaker
                await HostCircuitBreaker.shared.recordSuccess(for: url)
                
                return data
            } catch {
                diagnosticManager.logFailure(url: url, error: error)
                
                // PERF-05: Record failure for host circuit breaker
                await HostCircuitBreaker.shared.recordFailure(for: url)
                
                if attempts >= retryCount {
                    throw error
                }
                
                // Exponential backoff
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempts)) * 1_000_000_000))
            }
        }
        
        throw URLError(.unknown)
    }
    
    func performHeadRequest(url: URL) async throws -> URLResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        return response
    }
    
    func performPostRequest(url: URL, body: Data, contentType: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        
        let (data, response) = try await session.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
        
        return data
    }
    
    // MARK: - Helper Methods
    
    func validateFeedURL(_ url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        
        let (_, response) = try await session.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
    
    func getLatestEpisodeDate(for url: URL) async -> Date? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        
        guard let (_, response) = try? await session.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              let lastModified = httpResponse.allHeaderFields["Last-Modified"] as? String else {
            return nil
        }
        
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: lastModified)
    }
}

/// Manages response parsing
final class ResponseManager {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "ResponseManager")
    private let decoder = JSONDecoder()
    
    func decode<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            Self.logger.error("Decoding error: \(error)")
            throw error
        }
    }
}

/// Manages network caching with LRU eviction (max 200 entries or 50 MB)
actor NetworkCacheManager {
    private var memoryCache: [URL: Data] = [:]
    private var accessOrder: [URL] = []
    private var totalBytes: Int = 0
    private let maxEntries = 200
    private let maxBytes = 50 * 1024 * 1024 // 50 MB

    init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.clearAll() }
        }
    }

    func getData(for url: URL, policy: CachePolicy) -> Data? {
        if policy == .reloadIgnoringLocalCacheData {
            return nil
        }
        guard let data = memoryCache[url] else { return nil }
        touchEntry(url)
        return data
    }

    func getStaleData(for url: URL) -> Data? {
        guard let data = memoryCache[url] else { return nil }
        touchEntry(url)
        return data
    }

    func saveData(_ data: Data, for url: URL) {
        if let existing = memoryCache[url] {
            totalBytes -= existing.count
            accessOrder.removeAll { $0 == url }
        }
        memoryCache[url] = data
        accessOrder.append(url)
        totalBytes += data.count
        evictIfNeeded()
    }

    func clearAll() {
        memoryCache.removeAll()
        accessOrder.removeAll()
        totalBytes = 0
    }

    private func touchEntry(_ url: URL) {
        accessOrder.removeAll { $0 == url }
        accessOrder.append(url)
    }

    private func evictIfNeeded() {
        while (memoryCache.count > maxEntries || totalBytes > maxBytes), let lru = accessOrder.first {
            accessOrder.removeFirst()
            if let evicted = memoryCache.removeValue(forKey: lru) {
                totalBytes -= evicted.count
            }
        }
    }
}

/// Manages diagnostics and monitoring
final class DiagnosticManager {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "DiagnosticManager")

    func logSuccess(url: URL) {
        Self.logger.debug("Request success: \(url.lastPathComponent)")
    }
    
    func logFailure(url: URL, error: Error) {
        Self.logger.warning("Request failed: \(url.lastPathComponent) - \(error.localizedDescription)")
    }
}

// MARK: - Request Deduplicator

/// Actor that prevents duplicate concurrent network requests to the same URL.
/// When multiple parts of the app request the same resource simultaneously,
/// only one network call is made and the result is shared with all waiters.
actor RequestDeduplicator {
    private let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "RequestDeduplicator")
    /// Tracks in-flight requests by URL
    private var inFlightRequests: [URL: Task<Data, Error>] = [:]
    
    /// Metrics tracking for debugging
    private var deduplicationHits: Int = 0
    private var totalRequests: Int = 0
    
    /// Deduplicate a request to the given URL.
    /// - Parameters:
    ///   - url: The URL being fetched
    ///   - fetch: The closure that performs the actual network request
    /// - Returns: The fetched data
    func deduplicate(url: URL, fetch: @Sendable @escaping () async throws -> Data) async throws -> Data {
        totalRequests += 1
        
        // Check for existing in-flight request
        if let existingTask = inFlightRequests[url] {
            deduplicationHits += 1
            logger.debug("Deduplication hit for: \(url.lastPathComponent) (\(self.deduplicationHits)/\(self.totalRequests) deduplicated)")
            return try await existingTask.value
        }
        
        // Create new task for this URL
        let task = Task<Data, Error> {
            defer {
                // Remove from in-flight when done
                Task { await self.removeRequest(for: url) }
            }
            return try await fetch()
        }
        
        inFlightRequests[url] = task
        return try await task.value
    }
    
    /// Remove a request from the in-flight tracking
    private func removeRequest(for url: URL) {
        inFlightRequests[url] = nil
    }
    
    /// Cancel all in-flight requests
    func cancelAll() {
        let cancelledCount = inFlightRequests.count
        for task in inFlightRequests.values {
            task.cancel()
        }
        inFlightRequests.removeAll()
        logger.info("Cancelled \(cancelledCount) in-flight requests")
    }
    
}
