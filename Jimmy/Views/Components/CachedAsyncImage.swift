import SwiftUI
import UIKit

/// A SwiftUI view that loads and caches images efficiently
/// Replacement for AsyncImage with better caching capabilities
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    private let url: URL?
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder
    
    @State private var image: UIImage?
    @State private var isLoading: Bool = false
    @State private var retryCount: Int = 0
    @State private var hasFailedToLoad: Bool = false
    @ObservedObject private var imageCache = BulletproofImageCache.shared
    
    private let maxRetries = 3
    private let retryDelay: TimeInterval = 1.0
    
    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
    }
    
    var body: some View {
        Group {
            if let image = image {
                content(Image(uiImage: image))
                    .transition(.opacity.combined(with: .scale))
            } else {
                placeholder()
                    .transition(.opacity)
                    .onAppear {
                        loadImage()
                    }
            }
        }
        .motionGated(.easeInOut(duration: 0.2), value: image)
        .onChange(of: url) { _, newURL in
            // Only reset image if the new URL is different and not cached
            if let newURL = newURL, !imageCache.isImageCached(url: newURL) {
                image = nil
            }
            loadImage()
        }
    }
    
    private func loadImage() {
        guard let url = url else { return }
        
        // Reset retry state when loading new URL
        if retryCount == 0 {
            hasFailedToLoad = false
        }
        
        // Check if image is already cached to avoid showing loading state
        let isCached = imageCache.isImageCached(url: url)
        if isCached {
            // Image is cached, load it directly
            imageCache.loadImage(from: url) { [url] loadedImage in
                // Only update if the URL hasn't changed while loading
                if self.url == url {
                    if let loadedImage = loadedImage {
                        self.image = loadedImage
                        self.hasFailedToLoad = false
                        self.retryCount = 0
                    } else {
                        self.handleImageLoadFailure()
                    }
                    self.isLoading = false
                }
            }
        } else {
            // Image not cached, show loading state
            isLoading = true
            
            imageCache.loadImage(from: url) { [url] loadedImage in
                // Only update if the URL hasn't changed while loading
                if self.url == url {
                    if let loadedImage = loadedImage {
                        Motion.animate(.easeInOut(duration: 0.2)) {
                            self.image = loadedImage
                            self.hasFailedToLoad = false
                            self.retryCount = 0
                        }
                    } else {
                        self.handleImageLoadFailure()
                    }
                    self.isLoading = false
                }
            }
        }
    }
    
    private func handleImageLoadFailure() {
        guard retryCount < maxRetries else {
            hasFailedToLoad = true
            return
        }
        
        retryCount += 1
        let delay = retryDelay * pow(2.0, Double(retryCount - 1)) // Exponential backoff
        
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if self.url != nil && !self.hasFailedToLoad {
                self.loadImage()
            }
        }
    }
}

// MARK: - Convenience Initializers

extension CachedAsyncImage where Content == Image, Placeholder == Color {
    /// Simplified initializer with default placeholder
    init(url: URL?) {
        self.init(
            url: url,
            content: { image in image },
            placeholder: { Color.gray.opacity(0.3) }
        )
    }
}

extension CachedAsyncImage where Placeholder == Color {
    /// Initializer with custom content but default placeholder
    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content
    ) {
        self.init(
            url: url,
            content: content,
            placeholder: { Color.gray.opacity(0.3) }
        )
    }
}

extension CachedAsyncImage where Content == Image {
    /// Initializer with custom placeholder but default content
    init(
        url: URL?,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.init(
            url: url,
            content: { image in image },
            placeholder: placeholder
        )
    }
}

// MARK: - Podcast-specific Convenience Views

/// Specialized view for podcast artwork with standardized styling
struct PodcastArtworkView: View {
    let artworkURL: URL?
    let size: CGFloat
    let cornerRadius: CGFloat
    
    @State private var retryCount = 0
    @State private var hasFailedToLoad = false
    
    private let maxRetries = 2
    
    init(
        artworkURL: URL?,
        size: CGFloat = 60,
        cornerRadius: CGFloat = 8
    ) {
        self.artworkURL = artworkURL
        self.size = size
        self.cornerRadius = cornerRadius
    }
    
    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(.systemBackground))
                .frame(width: size, height: size)
            
            BulletproofAsyncImage(url: artworkURL, size: CoverSize(points: size)) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            } placeholder: {
                Rectangle()
                    .fill(Color(.systemGray5))
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: size / 4))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Unified Empty State Component

/// Unified empty state view for consistent styling across Library, Queue, and Now Playing views
struct UnifiedEmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    let iconSize: CGFloat
    let spacing: CGFloat
    
    init(
        icon: String,
        title: String,
        subtitle: String,
        iconSize: CGFloat = 64,
        spacing: CGFloat = 20
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.iconSize = iconSize
        self.spacing = spacing
    }
    
    var body: some View {
        VStack(spacing: spacing) {
            Spacer()
            
            VStack(spacing: 16) {
                // Icon
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: .thin))
                    .foregroundStyle(Color(.systemGray3))
                
                // Text content
                VStack(spacing: 8) {
                    Text(title)
                        .font(.jimmy(.title2, weight: .semibold))
                        .foregroundStyle(.primary)
                    
                    Text(subtitle)
                        .font(.jimmy(.body))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 40)
            
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("Library Empty State") {
    UnifiedEmptyStateView(
        icon: "rectangle.grid.3x2",
        title: "No Podcasts Yet",
        subtitle: "Your subscribed podcasts will appear here. Go to Discover to find and subscribe to podcasts."
    )
}

#Preview("Queue Empty State") {
    UnifiedEmptyStateView(
        icon: "list.bullet",
        title: "Your queue is empty",
        subtitle: "Add episodes from your podcasts to build your listening queue"
    )
}

#Preview("Now Playing Empty State") {
    UnifiedEmptyStateView(
        icon: "music.note.house",
        title: "No Episode Playing",
        subtitle: "Choose an episode from your queue or library to start listening",
        iconSize: 72,
        spacing: 24
    )
} 