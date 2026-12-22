import Foundation
import OSLog

/// One message in the chat transcript.
struct AssistantMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case assistant
    }

    let id = UUID()
    let role: Role
    var text: String
}

/// Drives the assistant chat screen: sends prompts to `session`, streams the reply into the
/// transcript, and exposes `confirmations` so the view can show a confirm button for
/// `unsubscribe`/`clearQueue`. `session` is `nil` when the model is unavailable — the view shows
/// `availability`'s reason instead of a chat in that case, so `send` is never called.
@MainActor
@Observable
final class AssistantViewModel {
    private static let logger = Logger(subsystem: "com.chenkahana.Jimmy", category: "Assistant")
    private(set) var messages: [AssistantMessage] = []
    private(set) var isResponding = false
    let availability: AssistantAvailability
    let confirmations: AssistantConfirmationBroker

    private let actions: AssistantActions
    private let session: AssistantModelSession?

    /// `confirmations` must be the same broker passed to `AssistantFactory.makeTools` when
    /// building `session`'s tools — otherwise a tool's confirmation request would land in a
    /// broker nobody is watching.
    init(
        actions: AssistantActions,
        availability: AssistantAvailability,
        session: AssistantModelSession?,
        confirmations: AssistantConfirmationBroker
    ) {
        self.actions = actions
        self.availability = availability
        self.session = session
        self.confirmations = confirmations
    }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isResponding, let session else { return }

        messages.append(AssistantMessage(role: .user, text: trimmed))
        if Self.isDirectClearQueue(trimmed) {
            _ = confirmations.requestConfirmation(.clearQueue)
            return
        }
        let replyIndex = messages.count
        messages.append(AssistantMessage(role: .assistant, text: ""))

        isResponding = true
        defer { isResponding = false }

        do {
            for try await partial in session.streamResponse(to: trimmed) {
                messages[replyIndex].text = partial
            }
        } catch {
            Self.logger.error("Assistant response failed: \(String(describing: error), privacy: .private)")
            messages[replyIndex].text = String(localized: "The assistant isn't ready yet. Try again in a moment.")
        }
    }

    /// A small exact allowlist, not fuzzy keyword matching: questions, quoted text, negations,
    /// and compound requests still go through the normal tools. This path only registers a prompt.
    private static func isDirectClearQueue(_ text: String) -> Bool {
        let words = text.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return switch words {
        case "clear my queue", "clear the queue", "clear queue",
             "please clear my queue", "please clear the queue", "please clear queue": true
        default: false
        }
    }

    func confirmPending() async {
        await confirmations.confirmPending(using: actions)
    }
}
