import os
import Foundation
import ImageIO
import JimmyKit
import SwiftUI
import UIKit

/// How large a cover is decoded. A few sizes, not one per view, so screens can share what is in memory.
nonisolated enum CoverSize: Int, CaseIterable {
    /// The short side in pixels. Decoded, a square one takes 0.3, 1.4 or 8.6 MB.
    case row = 300, tile = 600, full = 1_500

    /// The smallest that is sharp at `points` on a 3x screen.
    init(points: CGFloat) {
        self = Self.allCases.first { CGFloat($0.rawValue) >= points * 3 } ?? .full
    }

    /// This size and the larger ones, smallest first.
    var orLarger: [CoverSize] { Self.allCases.filter { $0.rawValue >= rawValue } }
}

/// Bulletproof image caching system that combines the reliability of AsyncImage 
/// with advanced caching, retry logic, and fallback mechanisms
/// Based on the original working AsyncImage pattern but made bulletproof
final class BulletproofImageCache: ObservableObject {
    private nonisolated static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "BulletproofImageCache")
    static let shared = BulletproofImageCache()
    
    // MARK: - Configuration
    
    private nonisolated struct Config {
        static let memoryCapacity = 100 * 1024 * 1024  // Decoded covers
        static let encodedCapacity = 30 * 1024 * 1024  // The files they are decoded from
        static let diskCapacity = 200 * 1024 * 1024   // 200MB disk cache
        static let maxRetries = 3
        static let baseRetryDelay: TimeInterval = 1.0
        static let requestTimeout: TimeInterval = 30.0
        static let maxConcurrentDownloads = 5
    }
    
    // MARK: - Storage
    
    private let memoryCache = NSCache<NSString, UIImage>()
    /// Covers as downloaded, so another size needs no second download.
    private let encodedCache = NSCache<NSString, NSData>()
    private let diskCache: URLCache
    private let primarySession: URLSession
    private let fallbackConfiguration: @Sendable () -> URLSessionConfiguration
    
    // Track ongoing downloads to prevent duplicates
    private var activeDownloads: [URL: Task<Data?, Never>] = [:]
    private var activeDecodes: [NSString: Task<UIImage?, Never>] = [:]
    
    // MARK: - Initialization
    
    init(diskCache: URLCache? = nil, primarySession: URLSession = .shared,
         fallbackConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        self.primarySession = primarySession
        self.fallbackConfiguration = fallbackConfiguration
        // Setup memory cache
        memoryCache.totalCostLimit = Config.memoryCapacity
        encodedCache.totalCostLimit = Config.encodedCapacity
        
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
            MainActor.assumeIsolated {
                self?.memoryCache.removeAllObjects()
                self?.encodedCache.removeAllObjects()
            }
            Self.logger.info("BulletproofImageCache: Cleared memory cache due to memory warning")
        }
    }
    
    // MARK: - Public API
    
    /// The best image already in memory, whatever its size, so a view can show it on its first frame.
    func memoryCachedImage(for url: URL) -> UIImage? {
        CoverSize.allCases.reversed().lazy.compactMap { self.memoryCache.object(forKey: self.cacheKey(url, $0)) }.first
    }

    /// The image in memory that is sharp at `size`.
    func memoryCachedImage(for url: URL, size: CoverSize) -> UIImage? {
        size.orLarger.lazy.compactMap { self.memoryCache.object(forKey: self.cacheKey(url, $0)) }.first
    }

    /// Load image with bulletproof caching and retry logic, decoded off the main thread to `size`.
    func loadImage(from url: URL, size: CoverSize = .full) async -> UIImage? {
        if let cachedImage = memoryCachedImage(for: url, size: size) { return cachedImage }

        // Several rows can show the same cover.
        let key = cacheKey(url, size)
        if let existingTask = activeDecodes[key] { return await existingTask.value }
        let task = Task<UIImage?, Never> {
            guard let data = await self.encodedImage(from: url),
                  let image = await Self.decode(data, size: size) else { return nil }
            self.memoryCache.setObject(image, forKey: key, cost: Self.cost(of: image))
            return image
        }
        activeDecodes[key] = task
        let image = await task.value
        activeDecodes.removeValue(forKey: key)
        return image
    }

    /// The cover as downloaded: from memory, disk or the network.
    private func encodedImage(from url: URL) async -> Data? {
        let key = url.absoluteString as NSString
        if let data = encodedCache.object(forKey: key) { return data as Data }
        if let existingTask = activeDownloads[url] { return await existingTask.value }

        let request = Self.artworkRequest(for: url)
        let downloadTask = Task<Data?, Never> {
            if let data = await self.readDiskImage(for: request) { return data }
            return await self.downloadImageWithRetries(for: request)
        }
        activeDownloads[url] = downloadTask
        let data = await downloadTask.value
        activeDownloads.removeValue(forKey: url)
        if let data { encodedCache.setObject(data as NSData, forKey: key, cost: data.count) }
        return data
    }

    /// Decodes only as many pixels as `size` needs. Drawing a `UIImage(data:)` decodes every pixel of a
    /// cover that is often 3000 wide, on the way to the screen.
    @concurrent
    private nonisolated static func decode(_ data: Data, size: CoverSize) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        // ImageIO limits the long side. A cover that fills a square needs its short side to be sharp.
        var longSide = Double(size.rawValue)
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, min(width, height) > 0 {
            longSide *= min(max(width, height) / min(width, height), 3)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(longSide.rounded(.up)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    private static func cost(of image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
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
        // Check memory cache
        if memoryCachedImage(for: url) != nil {
            return true
        }
        
        // Check disk cache
        return Self.retainedResponse(in: diskCache, for: Self.artworkRequest(for: url)) != nil
    }
    
    /// Clear all caches (memory and disk)
    func clearAllCaches() {
        memoryCache.removeAllObjects()
        encodedCache.removeAllObjects()
        diskCache.removeAllCachedResponses()
        Self.logger.info("BulletproofImageCache: Cleared all caches")
    }

    /// Preload images in background
    func preloadImages(urls: Set<URL>, size: CoverSize) {
        guard !urls.isEmpty else { return }
        
        let notInMemory = urls.filter { memoryCachedImage(for: $0) == nil }
        guard !notInMemory.isEmpty else { return }
        let diskCache = diskCache
        Task(priority: .background) {
            let missing = await Self.urlsMissing(from: diskCache, among: notInMemory)
            await withTaskGroup(of: Void.self) { group in
                for url in missing {
                    group.addTask {
                        _ = await self.loadImage(from: url, size: size)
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
    
    private func downloadImageWithRetries(for request: URLRequest) async -> Data? {
        guard let url = request.url else { return nil }
        var lastError: Error?
        
        for attempt in 0..<Config.maxRetries {
            do {
                // Use the bulletproof approach: Multiple fallback strategies
                return try await downloadImageWithFallbacks(for: request)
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
    private nonisolated func readDiskImage(for request: URLRequest) async -> Data? {
        guard let entry = Self.retainedResponse(in: diskCache, for: request) else { return nil }
        do {
            try Self.validateImage(data: entry.data, response: entry.response)
            return entry.data
        } catch {
            diskCache.removeCachedResponse(for: request)
            return nil
        }
    }

    @concurrent
    private nonisolated func downloadImageWithFallbacks(for request: URLRequest) async throws -> Data {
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

    private nonisolated func fetchImage(for request: URLRequest, with session: URLSession) async throws -> Data {
        let redirects = ArtworkRedirectTrace()
        let requestTime = ContinuousClock.now
        let (data, response) = try await session.data(for: request, delegate: redirects)
        let elapsed = requestTime.duration(to: ContinuousClock.now).components
        let responseTime = Date.now
        let responseDelay = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        try Self.validateImage(data: data, response: response)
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
        return data
    }

    private nonisolated static func validateImage(data: Data, response: URLResponse) throws {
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
              UIImage(data: data) != nil else {
            throw URLError(.cannotDecodeContentData)
        }
        // ImageIO can decode a partial PNG and even report it complete. Require IEND.
        if CGImageSourceGetType(source) as String? == "public.png",
           !data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]) {
            throw URLError(.cannotDecodeContentData)
        }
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

    private func cacheKey(_ url: URL, _ size: CoverSize) -> NSString {
        "\(size.rawValue) \(url.absoluteString)" as NSString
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
    private let size: CoverSize
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder
    
    @State private var image: UIImage?
    @State private var isLoading = false
    @ObservedObject private var imageCache = BulletproofImageCache.shared
    
    init(
        url: URL?,
        size: CoverSize,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.size = size
        self.content = content
        self.placeholder = placeholder
        // An image already in memory shows on the first frame instead of fading in over a placeholder.
        // A smaller one, such as a row's on the page it opens, stands in until this size is decoded.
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
        .task(id: CoverRequest(url: url, size: size)) {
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
        let loadedImage = await imageCache.loadImage(from: url, size: size)
        
        await MainActor.run {
            self.image = loadedImage ?? imageCache.memoryCachedImage(for: url)
            self.isLoading = false
        }
    }
}

private nonisolated struct CoverRequest: Equatable {
    let url: URL?
    let size: CoverSize
}
