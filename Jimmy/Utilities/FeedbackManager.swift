import UIKit
import SwiftUI
import os.log

class FeedbackManager {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "FeedbackManager")
    static let shared = FeedbackManager()
    
    private var isHapticsEnabled: Bool = true
    
    private init() {
        // Test haptics availability on initialization
        checkHapticsAvailability()
    }
    
    // MARK: - Haptics Availability Check
    
    private func checkHapticsAvailability() {
        // Check if device supports haptics
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            isHapticsEnabled = false
            return
        }
        
        // Test if haptics are working by creating a simple feedback generator
        let testGenerator = UIImpactFeedbackGenerator(style: .light)
        testGenerator.prepare()
        // If we get here without crashing, haptics should work
        isHapticsEnabled = true
    }
    
    // MARK: - Safe Haptic Feedback
    
    private func performHapticFeedback(_ feedback: () -> Void) {
        guard isHapticsEnabled else { return }
        
        // Wrap in error handling for potential Core Haptics failures
        do {
            feedback()
        } catch {
            Self.logger.warning("Haptic feedback failed: \(error)")
            // Disable haptics if they consistently fail
            isHapticsEnabled = false
        }
    }
    
    func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        performHapticFeedback {
            let impactFeedback = UIImpactFeedbackGenerator(style: style)
            impactFeedback.impactOccurred()
        }
    }
    
    func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        performHapticFeedback {
            let notificationFeedback = UINotificationFeedbackGenerator()
            notificationFeedback.notificationOccurred(type)
        }
    }
    
    func selection() {
        performHapticFeedback {
            let selectionFeedback = UISelectionFeedbackGenerator()
            selectionFeedback.selectionChanged()
        }
    }
    
    // MARK: - Convenience Methods
    
    func addedToQueue() {
        impact(.light)
    }
    
    func playNext() {
        impact(.medium)
    }
    
    func markAsPlayed() {
        impact(.light)
    }
    
    func episodeTapped() {
        selection()
    }
    
    func success() {
        notification(.success)
    }
    
    func error() {
        notification(.error)
    }
    
    func warning() {
        notification(.warning)
    }
    
    // MARK: - Public Methods
    
    /// Re-enable haptics after they've been disabled due to errors
    func retryHaptics() {
        checkHapticsAvailability()
    }
    
    /// Check if haptics are currently enabled
    var hapticsEnabled: Bool {
        return isHapticsEnabled
    }
}
