import os
import Foundation
import ImageIO
import JimmyKit
import SwiftUI
import UIKit

/// Bulletproof image caching system that combines the reliability of AsyncImage 
/// with advanced caching, retry logic, and fallback mechanisms
/// Based on the original working AsyncImage pattern but made bulletproof
final class BulletproofImageCache: ObservableObject {
    private nonisolated static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "BulletproofImageCache")
    static let shared = BulletproofImageCache()
    
    // MARK: - Configuration
    
    private nonisolated struct Config {
        static let memoryCapacity = 50 * 1024 * 1024  // 50MB memory cache
        static let diskCapacity = 200 * 1024 * 1024   // 200MB disk cache
        static let maxRetries = 3
        static let baseRetryDelay: TimeInterval = 1.0
        static let requestTimeout: TimeInterval = 30.0
        static let maxConcurrentDownloads = 5
    }
    
    // MARK: - Storage
    
    private let memoryCache = NSCache<NSString, UIImage>()
    private let diskCache: URLCache
    private let primarySession: URLSession
    private let fallbackConfiguration: @Sendable () -> URLSessionConfiguration
    
    // Track ongoing downloads to prevent duplicates
    private var activeDownloads: [URL: Task<UIImage?, Never>] = [:]
    
    // MARK: - Initialization
    
    init(diskCache: URLCache? = nil, primarySession: URLSession = .shared,
         fallbackConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        self.primarySession = primarySession
        self.fallbackConfiguration = fallbackConfiguration
        // Setup memory cache
        memoryCache.totalCostLimit = Config.memoryCapacity
        memoryCache.countLimit = 200 // Reasonable number of images
        
        // Setup disk cache using URLCache (proven reliable)
        self.diskCache = diskCache ?? URLCache(
            memoryCapacity: 0, // We handle memory caching separately
            diskCapacity: Config.diskCapacity,
            diskPath: "BulletproofImageCache"
        )
        
        // Handle memory warnings
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Delivered on `.main`, per the `queue:` argument.
            MainActor.assumeIsolated { self?.memoryCache.removeAllObjects() }
            Self.logger.info("BulletproofImageCache: Cleared memory cache due to memory warning")
        }
    }
    
    // MARK: - Public API
    
    /// The image if it's already in memory, so a view can show it on its first frame.
    func memoryCachedImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: cacheKeyForURL(url))
    }

    /// Load image with bulletproof caching and retry logic
    func loadImage(from url: URL) async -> UIImage? {
        // 1. Check memory cache first (fastest)
        let cacheKey = cacheKeyForURL(url)
        if let cachedImage = memoryCache.object(forKey: cacheKey) {
            return cachedImage
        }
        
        // 2. Check if download is already in progress
        if let existingTask = activeDownloads[url] {
            return await existingTask.value
        }
        
        // 3. Start new download task
        let request = Self.artworkRequest(for: url)
        let downloadTask = Task<UIImage?, Never> {
            if let image = await self.readDiskImage(for: request) {
                self.cacheImage(image, for: url)
                return image
            }
            return await self.downloadImageWithRetries(for: request)
        }
        activeDownloads[url] = downloadTask
        
        // 4. Wait for download and cleanup
        let result = await downloadTask.value
        
        activeDownloads.removeValue(forKey: url)
        
        return result
    }
    
    /// Load image with completion handler (for SwiftUI compatibility)
    func loadImage(from url: URL, completion: @escaping (UIImage?) -> Void) {
        Task {
            let image = await loadImage(from: url)
            await MainActor.run {
                completion(image)
            }
        }
    }
    
    /// Check if image is cached (memory or disk)
    func isImageCached(url: URL) -> Bool {
        let cacheKey = cacheKeyForURL(url)
        
        // Check memory cache
        if memoryCache.object(forKey: cacheKey) != nil {
            return true
        }
        
        // Check disk cache
        return Self.retainedResponse(in: diskCache, for: Self.artworkRequest(for: url)) != nil
    }
    
    /// Clear all caches (memory and disk)
    func clearAllCaches() {
        memoryCache.removeAllObjects()
        diskCache.removeAllCachedResponses()
        Self.logger.info("BulletproofImageCache: Cleared all caches")
    }

    /// Preload images in background
    func preloadImages(urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        
        let notInMemory = urls.filter { memoryCache.object(forKey: cacheKeyForURL($0)) == nil }
        guard !notInMemory.isEmpty else { return }
        let diskCache = diskCache
        Task(priority: .background) {
            let missing = await Self.urlsMissing(from: diskCache, among: notInMemory)
            await withTaskGroup(of: Void.self) { group in
                for url in missing {
                    group.addTask {
                        _ = await self.loadImage(from: url)
                    }
                }
            }
        }
    }
    
    /// The disk-cache lookups for `preloadImages`, off the main actor: one synchronous
    /// `URLCache` read per artwork URL adds up on a large library.
    @concurrent
    private nonisolated static func urlsMissing(from diskCache: URLCache, among urls: Set<URL>) async -> [URL] {
        urls.filter { retainedResponse(in: diskCache, for: artworkRequest(for: $0)) == nil }
    }

    // MARK: - Private Implementation
    
    private func downloadImageWithRetries(for request: URLRequest) async -> UIImage? {
        guard let url = request.url else { return nil }
        var lastError: Error?
        
        for attempt in 0..<Config.maxRetries {
            do {
                // Use the bulletproof approach: Multiple fallback strategies
                let image = try await downloadImageWithFallbacks(for: request)
                
                // Cache successful download
                if let image = image {
                    cacheImage(image, for: url)
                    return image
                }
            } catch {
                lastError = error
                
                // If not the last attempt, wait with exponential backoff
                if attempt < Config.maxRetries - 1 {
                    let delay = Config.baseRetryDelay * pow(2.0, Double(attempt))
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
        }
        
        let errDesc = lastError?.localizedDescription ?? "unknown error"
        Self.logger.error("BulletproofImageCache: Failed to load \(url.absoluteString) after \(Config.maxRetries) attempts - \(errDesc)")
        return nil
    }
    
    private nonisolated static func artworkRequest(for url: URL) -> URLRequest {
        // Keep the original GET identity, including the query, even if the server redirects.
        URLRequest(url: SecureURL.upgraded(url))
    }

    @concurrent
    private nonisolated func readDiskImage(for request: URLRequest) async -> UIImage? {
        guard let entry = Self.retainedResponse(in: diskCache, for: request) else { return nil }
        guard let image = try? Self.validatedImage(data: entry.data, response: entry.response) else {
            diskCache.removeCachedResponse(for: request)
            return nil
        }
        return image
    }

    @concurrent
    private nonisolated func downloadImageWithFallbacks(for request: URLRequest) async throws -> UIImage? {
        do {
            return try await fetchImage(for: request, with: primarySession)
        } catch {
            Self.logger.warning("BulletproofImageCache: Primary request failed, trying ephemeral session")
            let config = fallbackConfiguration()
            config.timeoutIntervalForRequest = Config.requestTimeout
            config.timeoutIntervalForResource = Config.requestTimeout * 2
            config.httpMaximumConnectionsPerHost = 2
            config.waitsForConnectivity = false
            if request.url?.absoluteString.contains("imgix") == true {
                config.httpAdditionalHeaders = ["Connection": "close", "HTTP-Version": "1.1"]
            }
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            return try await fetchImage(for: request, with: session)
        }
    }

    private nonisolated func fetchImage(for request: URLRequest, with session: URLSession) async throws -> UIImage {
        let redirects = ArtworkRedirectTrace()
        let requestTime = ContinuousClock.now
        let (data, response) = try await session.data(for: request, delegate: redirects)
        let elapsed = requestTime.duration(to: ContinuousClock.now).components
        let responseTime = Date.now
        let responseDelay = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let image = try Self.validatedImage(data: data, response: response)
        // A destination's headers do not authorize a disk alias for the original URL.
        if !redirects.didRedirect, let http = response as? HTTPURLResponse,
           Self.hasMatchingURL(http, request),
           let freshness = Self.diskFreshness(for: http, receivedAt: responseTime) {
            let apparentAge = responseTime.timeIntervalSince(freshness.origin)
            let initialAge = max(apparentAge, freshness.age + responseDelay)
            let expiry = min(freshness.origin.addingTimeInterval(freshness.lifetime),
                             responseTime.addingTimeInterval(freshness.lifetime - initialAge))
            if expiry > .now {
                diskCache.storeCachedResponse(
                    CachedURLResponse(response: response, data: data,
                                      userInfo: ["artworkOriginExpiry": expiry, "artworkDirectResponse": true],
                                      storagePolicy: .allowed),
                    for: request
                )
            }
        }
        return image
    }

    private nonisolated static func validatedImage(data: Data, response: URLResponse) throws -> UIImage {
        if let http = response as? HTTPURLResponse {
            guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil else {
                throw URLError(.badServerResponse)
            }
            if let type = http.mimeType?.lowercased(),
               !type.hasPrefix("image/"), type != "application/octet-stream" {
                throw URLError(.cannotDecodeContentData)
            }
            let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            let length = http.expectedContentLength
            if (encoding == nil || encoding == "identity"), length >= 0, length != data.count {
                throw URLError(.cannotDecodeContentData)
            }
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let image = UIImage(data: data) else {
            throw URLError(.cannotDecodeContentData)
        }
        // ImageIO can decode a partial PNG and even report it complete. Require IEND.
        if CGImageSourceGetType(source) as String? == "public.png",
           !data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]) {
            throw URLError(.cannotDecodeContentData)
        }
        return image
    }

    private nonisolated static func hasMatchingURL(_ response: HTTPURLResponse, _ request: URLRequest) -> Bool {
        guard let original = request.url?.absoluteString else { return false }
        return response.url?.absoluteString == original
    }

    private nonisolated static func retainedResponse(in cache: URLCache, for request: URLRequest) -> CachedURLResponse? {
        let now = Date.now
        guard let entry = cache.cachedResponse(for: request), let http = entry.response as? HTTPURLResponse,
              http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil,
              hasMatchingURL(http, request),
              // An older entry doesn't establish whether the request redirected.
              entry.userInfo?["artworkDirectResponse"] as? Bool == true,
              let freshness = diskFreshness(for: http, receivedAt: now),
              let expiry = entry.userInfo?["artworkOriginExpiry"] as? Date,
              expiry <= freshness.origin.addingTimeInterval(freshness.lifetime),
              expiry > now else { return nil }
        return entry
    }

    private nonisolated static func diskFreshness(
        for response: HTTPURLResponse, receivedAt: Date
    ) -> (origin: Date, lifetime: TimeInterval, age: TimeInterval)? {
        // The on-disk key is only the original GET URL. It does not bind request-header variants.
        guard response.value(forHTTPHeaderField: "Vary") == nil,
              response.value(forHTTPHeaderField: "Pragma") == nil,
              let origin = httpDate(response.value(forHTTPHeaderField: "Date")), origin <= receivedAt else {
            return nil
        }
        let controls = response.value(forHTTPHeaderField: "Cache-Control") ?? ""
        let directives = controls.lowercased().split(separator: ",").map {
            $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard !directives.contains(where: {
            ["no-store", "no-cache", "must-revalidate"].contains($0.first ?? "")
                || ($0.first != "max-age" && $0.contains { $0.contains("\"") })
        }) else { return nil }
        let age: TimeInterval
        if let value = response.value(forHTTPHeaderField: "Age") {
            guard let seconds = deltaSeconds(value) else { return nil }
            age = seconds
        } else {
            age = 0
        }

        let expires: Date?
        if let value = response.value(forHTTPHeaderField: "Expires") {
            guard let date = httpDate(value) else { return nil }
            expires = date
        } else {
            expires = nil
        }
        let maxAges = directives.filter { $0.first == "max-age" }
        let lifetime: TimeInterval
        if let maxAge = maxAges.first {
            guard maxAges.count == 1, maxAge.count == 2,
                  let seconds = deltaSeconds(maxAge[1], allowQuotes: true) else { return nil }
            lifetime = seconds
        } else if let expires {
            lifetime = expires.timeIntervalSince(origin)
        } else {
            // No explicit publisher freshness: display a valid image but don't persist it.
            return nil
        }
        let cappedLifetime = min(24 * 60 * 60, lifetime)
        guard cappedLifetime > 0 else { return nil }
        return (origin, cappedLifetime, age)
    }

    private nonisolated static func deltaSeconds(_ input: String, allowQuotes: Bool = false) -> TimeInterval? {
        var value = input.trimmingCharacters(in: .whitespaces)
        if allowQuotes && value.first == "\"" && value.last == "\"" && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let seconds = UInt64(value) else { return nil }
        return TimeInterval(seconds)
    }

    private nonisolated static func httpDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        parser.isLenient = false
        guard let date = parser.date(from: value), parser.string(from: date) == value else { return nil }
        return date
    }

    private func cacheImage(_ image: UIImage, for url: URL) {
        let cacheKey = cacheKeyForURL(url)
        
        // Cache in memory
        memoryCache.setObject(image, forKey: cacheKey)
        
        Self.logger.debug("BulletproofImageCache: Cached image for \(url.absoluteString)")
    }
    
    private nonisolated func cacheKeyForURL(_ url: URL) -> NSString {
        return url.absoluteString as NSString
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

private nonisolated final class ArtworkRedirectTrace: NSObject, URLSessionTaskDelegate {
    private let redirected = OSAllocatedUnfairLock(initialState: false)

    var didRedirect: Bool { redirected.withLock { $0 } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirected.withLock { $0 = true }
        completionHandler(request)
    }
}

// MARK: - SwiftUI Integration

/// Bulletproof replacement for AsyncImage that combines reliability with advanced caching
/// Uses the original AsyncImage pattern but with bulletproof networking underneath
struct BulletproofAsyncImage<Content: View, Placeholder: View>: View {
    private let url: URL?
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder
    
    @State private var image: UIImage?
    @State private var isLoading = false
    @ObservedObject private var imageCache = BulletproofImageCache.shared
    
    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        // An image already in memory shows on the first frame instead of fading in over a placeholder.
        _image = State(initialValue: url.flatMap { BulletproofImageCache.shared.memoryCachedImage(for: $0) })
    }
    
    var body: some View {
        Group {
            if let image = image {
                content(Image(uiImage: image))
                    .transition(.opacity)
            } else {
                placeholder()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            await loadImage()
        }
        .motionGated(.easeInOut(duration: 0.2), value: image != nil)
    }
    
    private func loadImage() async {
        guard let url = url else {
            image = nil
            return
        }
        
        isLoading = true
        let loadedImage = await imageCache.loadImage(from: url)
        
        await MainActor.run {
            self.image = loadedImage
            self.isLoading = false
        }
    }
}

// MARK: - Convenience Extensions

extension BulletproofAsyncImage where Content == Image, Placeholder == Color {
    init(url: URL?) {
        self.init(
            url: url,
            content: { $0 },
            placeholder: { Color.gray.opacity(0.3) }
        )
    }
}

extension BulletproofAsyncImage where Placeholder == Color {
    init(url: URL?, @ViewBuilder content: @escaping (Image) -> Content) {
        self.init(
            url: url,
            content: content,
            placeholder: { Color.gray.opacity(0.3) }
        )
    }
}
