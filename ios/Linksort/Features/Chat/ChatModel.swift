import Foundation
import Observation
import LinksortKit

enum StreamingStatus: Equatable {
    case idle, connecting, streaming, done, error
}

/// Port of `useChat()` + `useConverse()` from `hooks/chat.js`.
@MainActor
@Observable
final class ChatModel {
    let api: APIClient
    let toasts: ToastCenter

    private(set) var conversations: [Conversation] = []
    private(set) var conversationsStatus: LoadStatus = .idle
    private(set) var activeConversationId: String?
    private(set) var conversationDetails: [String: Conversation] = [:]
    private(set) var activeStatus: LoadStatus = .idle
    private(set) var isCreatingConversation = false

    private(set) var streamingStatus: StreamingStatus = .idle
    private(set) var streamingResponse = StreamingResponse()
    private(set) var streamingError: String?
    private var streamTask: Task<Void, Never>?

    /// Current composer text, kept on the model so an unexpected 402 can
    /// restore the user's draft instead of dropping it.
    var draft: String = ""
    /// Set when the server rejects a chat request with 402 `upgrade_required`.
    private(set) var isAssistantRestricted = false
    /// Reads the user's `features.assistant` flag (defaults to `true` when unwired).
    var isAssistantEnabled: () -> Bool = { true }

    /// Invoked after a write tool succeeds so the app can refetch user/links.
    var onToolSuccess: ((String) -> Void)?
    /// Invoked when a link review starts (the server stamped `lastLinkReviewAt`),
    /// so the app can refresh the cached user.
    var onLinkReviewStarted: (() -> Void)?

    /// Ensures the review trigger fires at most once per foreground session
    /// (`hasAttemptedReviewThisLoad` in `hooks/chat.js`). The server-side
    /// `lastLinkReviewAt` stamp is the real safety net.
    private var hasAttemptedLinkReview = false

    init(api: APIClient, toasts: ToastCenter) {
        self.api = api
        self.toasts = toasts
    }

    var isStreaming: Bool { streamingStatus == .streaming || streamingStatus == .connecting }
    var isLoading: Bool { conversationsStatus.isLoading || isCreatingConversation }
    var assistantAvailable: Bool { isAssistantEnabled() && !isAssistantRestricted }

    func clearAssistantRestriction() {
        isAssistantRestricted = false
    }

    var activeConversation: Conversation? {
        guard let id = activeConversationId else { return nil }
        return conversationDetails[id]
    }

    var messages: [Message] { activeConversation?.messages ?? [] }

    // MARK: - Loading

    /// On open: list conversations; select the newest, or create one if none exist.
    func load() async {
        if conversationsStatus == .loaded, (activeConversationId != nil || !assistantAvailable) { return }
        conversationsStatus = .loading
        do {
            let list = try await api.getConversations()
            conversations = list
            conversationsStatus = .loaded
            if activeConversationId == nil {
                if let first = list.first {
                    await select(first.id)
                } else if assistantAvailable {
                    await createConversation(toastOnError: "Failed to create initial conversation")
                }
            }
        } catch let e as APIError {
            if e != .cancelled { conversationsStatus = .failed(e) }
        } catch {
            conversationsStatus = .failed(.unknown(error.localizedDescription))
        }
    }

    func select(_ id: String) async {
        activeConversationId = id
        if conversationDetails[id] == nil { activeStatus = .loading }
        do {
            let conv = try await api.getConversation(id: id)
            conversationDetails[id] = conv
            activeStatus = .loaded
        } catch let e as APIError {
            if e != .cancelled { activeStatus = .failed(e) }
        } catch {
            activeStatus = .failed(.unknown(error.localizedDescription))
        }
    }

    /// `handleCreateConversation` ("Clear Chat").
    @discardableResult
    func createConversation(toastOnError: String = "Failed to create conversation") async -> Conversation? {
        guard assistantAvailable else { return nil }
        isCreatingConversation = true
        defer { isCreatingConversation = false }
        do {
            let conv = try await api.createConversation()
            conversations.insert(conv, at: 0)
            conversationDetails[conv.id] = conv
            activeConversationId = conv.id
            activeStatus = .loaded
            return conv
        } catch let e as APIError where e.isUpgradeRequired {
            isAssistantRestricted = true
            return nil
        } catch {
            toasts.error(toastOnError, description: (error as? APIError)?.message ?? error.localizedDescription)
            return nil
        }
    }

    // MARK: - Link reviews

    /// Port of the one-shot effect in `ChatProvider`: when the chat pane is on
    /// screen, ask the server whether a review of recently saved links is due.
    /// On 201 the new conversation becomes active and the assistant's review
    /// streams in like a normal reply; on 204 nothing happens. Best-effort —
    /// failures are logged, never surfaced.
    func startLinkReviewIfDue(pageContext: PageContext) async {
        guard assistantAvailable, !hasAttemptedLinkReview, !isStreaming else { return }
        hasAttemptedLinkReview = true
        do {
            guard let review = try await api.startLinkReview() else { return }
            let conv = review.conversation
            conversations.insert(conv, at: 0)
            conversationDetails[conv.id] = conv
            activeConversationId = conv.id
            activeStatus = .loaded
            onLinkReviewStarted?()
            // No optimistic user bubble: the synthetic trigger message is hidden.
            let request = ConverseRequest(trigger: ConverseRequest.linkReviewTrigger, pageContext: pageContext)
            let task = Task { [weak self] in
                guard let self else { return }
                await self.stream(request, in: conv.id)
            }
            streamTask = task
            await task.value
        } catch let e as APIError where e.isUpgradeRequired {
            isAssistantRestricted = true
        } catch {
            #if DEBUG
            print("Link review failed: \(error)")
            #endif
        }
    }

    /// Allows one more review attempt (called when the app returns to the
    /// foreground, the mobile analogue of a page load).
    func resetLinkReviewAttempt() {
        hasAttemptedLinkReview = false
    }

    // MARK: - Sending

    func send(_ text: String, pageContext: PageContext) {
        guard assistantAvailable else { return }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isStreaming else { return }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == message {
            draft = ""
        }
        streamTask = Task { [weak self] in
            await self?.sendInternal(message, pageContext: pageContext)
        }
    }

    private func sendInternal(_ message: String, pageContext: PageContext) async {
        var conversationId = activeConversationId
        if conversationId == nil {
            conversationId = await createConversation()?.id
        }
        guard let conversationId else {
            if isAssistantRestricted, draft.isEmpty {
                draft = message
            }
            return
        }

        // Optimistic user message.
        let temp = Message(id: "temp-\(Int(Date().timeIntervalSince1970 * 1000))", sequenceNumber: -1, createdAt: Date(), role: .user, text: message, isToolUse: false)
        var conv = conversationDetails[conversationId] ?? Conversation(id: conversationId)
        conv.messages.append(temp)
        conversationDetails[conversationId] = conv

        await stream(ConverseRequest(message: message, pageContext: pageContext), in: conversationId, userMessage: message)
    }

    /// Runs one `converse` turn and folds the streamed content into the cache.
    private func stream(_ request: ConverseRequest, in conversationId: String, userMessage: String? = nil) async {
        streamingStatus = .connecting
        streamingResponse = StreamingResponse()
        streamingError = nil

        do {
            for try await event in api.converse(conversationId: conversationId, request) {
                if streamingStatus == .connecting { streamingStatus = .streaming }
                streamingResponse.apply(event)
                if let delta = event.toolUseDelta, delta.resolvedStatus == .success {
                    onToolSuccess?(delta.name)
                }
            }
            // Append the final content to the local cache (`convertToMessages`).
            var updated = conversationDetails[conversationId] ?? Conversation(id: conversationId)
            updated.messages.append(contentsOf: MessageGrouping.convertToMessages(streamingResponse.content))
            conversationDetails[conversationId] = updated
            streamingStatus = .done
        } catch let e as APIError {
            if e == .cancelled {
                // Keep whatever streamed so far.
                if !streamingResponse.isEmpty {
                    var updated = conversationDetails[conversationId] ?? Conversation(id: conversationId)
                    updated.messages.append(contentsOf: MessageGrouping.convertToMessages(streamingResponse.content))
                    conversationDetails[conversationId] = updated
                }
                streamingStatus = .idle
            } else if e.isUpgradeRequired {
                isAssistantRestricted = true
                streamingError = nil
                streamingStatus = .idle
                if let userMessage, draft.isEmpty {
                    draft = userMessage
                }
                // Roll back the optimistic update without showing an error toast.
                await select(conversationId)
            } else {
                streamingError = e.message
                streamingStatus = .error
                toasts.error("Failed to send message", description: e.message)
                // Roll back the optimistic update like the web client.
                await select(conversationId)
            }
        } catch {
            streamingError = error.localizedDescription
            streamingStatus = .error
            toasts.error("Failed to send message", description: error.localizedDescription)
        }
        streamingResponse = StreamingResponse()
    }

    func abort() {
        streamTask?.cancel()
        streamTask = nil
    }

    func reset() {
        abort()
        conversations = []
        conversationsStatus = .idle
        activeConversationId = nil
        conversationDetails = [:]
        activeStatus = .idle
        streamingStatus = .idle
        streamingResponse = StreamingResponse()
        streamingError = nil
        draft = ""
        isAssistantRestricted = false
        hasAttemptedLinkReview = false
    }
}
