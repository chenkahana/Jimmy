import SwiftUI
import UIKit

/// Service for managing accessibility features and enhancements
@MainActor
final class AccessibilityService: ObservableObject {
    static let shared = AccessibilityService()
    
    // MARK: - Published Properties
    @Published var isVoiceOverEnabled: Bool = false
    @Published var isReduceMotionEnabled: Bool = false
    @Published var isLargeTextEnabled: Bool = false
    @Published var preferredContentSizeCategory: ContentSizeCategory = .medium
    
    // MARK: - Private Properties
    private var notificationObservers: [NSObjectProtocol] = []
    
    private init() {
        setupAccessibilityObservers()
        updateAccessibilitySettings()
    }
    
    isolated deinit {
        removeNotificationObservers()
    }
    
    // MARK: - Public Methods
    
    /// Announce a message for VoiceOver users
    func announce(_ message: String) {
        guard isVoiceOverEnabled else { return }
        UIAccessibility.post(notification: .announcement, argument: message)
    }
    
    /// Get appropriate font size for current accessibility settings
    func scaledFont(for textStyle: Font.TextStyle, size: CGFloat? = nil) -> Font {
        if let size = size {
            return Font.system(size: size).weight(.regular)
        }
        return Font.system(textStyle)
    }
    
    // MARK: - Private Methods
    
    private func setupAccessibilityObservers() {
        let notificationCenter = NotificationCenter.default
        
        // VoiceOver status changes
        let voiceOverObserver = notificationCenter.addObserver(
            forName: UIAccessibility.voiceOverStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateAccessibilitySettings()
            }
        }
        notificationObservers.append(voiceOverObserver)
        
        // Reduce motion changes
        let reduceMotionObserver = notificationCenter.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateAccessibilitySettings()
            }
        }
        notificationObservers.append(reduceMotionObserver)
        
        // Content size category changes
        let contentSizeObserver = notificationCenter.addObserver(
            forName: UIContentSizeCategory.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateAccessibilitySettings()
            }
        }
        notificationObservers.append(contentSizeObserver)
    }
    
    private func updateAccessibilitySettings() {
        isVoiceOverEnabled = UIAccessibility.isVoiceOverRunning
        isReduceMotionEnabled = UIAccessibility.isReduceMotionEnabled
        
        let currentCategory = UIApplication.shared.preferredContentSizeCategory
        preferredContentSizeCategory = ContentSizeCategory(currentCategory)
        isLargeTextEnabled = currentCategory.isAccessibilityCategory
    }
    
    private func removeNotificationObservers() {
        notificationObservers.forEach { observer in
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
    }
}

// MARK: - ContentSizeCategory Extension
extension ContentSizeCategory {
    init(_ uiContentSizeCategory: UIContentSizeCategory) {
        switch uiContentSizeCategory {
        case .extraSmall: self = .extraSmall
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        case .extraLarge: self = .extraLarge
        case .extraExtraLarge: self = .extraExtraLarge
        case .extraExtraExtraLarge: self = .extraExtraExtraLarge
        case .accessibilityMedium: self = .accessibilityMedium
        case .accessibilityLarge: self = .accessibilityLarge
        case .accessibilityExtraLarge: self = .accessibilityExtraLarge
        case .accessibilityExtraExtraLarge: self = .accessibilityExtraExtraLarge
        case .accessibilityExtraExtraExtraLarge: self = .accessibilityExtraExtraExtraLarge
        default: self = .medium
        }
    }
}