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

    /// What is typed in the composer. It lives here so that a message that
    /// could not be sent is still there.
    var draft = ""
    /// The Plus prompt above the composer: something was asked of the
    /// assistant and the account doesn't include it.
    private(set) var isPlusPromptShown = false
    private let assistantAccess: @MainActor () -> AIAccess

    /// Invoked after a write tool succeeds so the app can refetch user/links.
    var onToolSuccess: ((String) -> Void)?
    /// Invoked when a link review starts (the server stamped `lastLinkReviewAt`),
    /// so the app can refresh the cached user.
    var onLinkReviewStarted: (() -> Void)?

    /// Ensures the review trigger fires at most once per foreground session
    /// (`hasAttemptedReviewThisLoad` in `hooks/chat.js`). The server-side
    /// `lastLinkReviewAt` stamp is the real safety net.
    private var hasAttemptedLinkReview = false

    init(api: APIClient, toasts: ToastCenter, access: @escaping @MainActor () -> AIAccess = { .allowed }) {
        self.api = api
        self.toasts = toasts
        self.assistantAccess = access
    }

    /// Without the assistant, or before AI is allowed, old chats stay readable
    /// and no AI request is sent.
    var access: AIAccess { assistantAccess() }
    var canAsk: Bool { access == .allowed }
    /// Something was asked of the assistant that it may not do. `ChatView`
    /// always shows why when it is for want of consent.
    private func showWhyNot() { isPlusPromptShown = access == .needsPlus }
    var isStreaming: Bool { streamingStatus == .streaming || streamingStatus == .connecting }
    var isLoading: Bool { conversationsStatus.isLoading || isCreatingConversation }

    var activeConversation: Conversation? {
        guard let id = activeConversationId else { return nil }
        return conversationDetails[id]
    }

    var messages: [Message] { activeConversation?.messages ?? [] }

    // MARK: - Loading

    /// On open: list conversations; select the newest, or create one if none
    /// exist and the assistant may be asked.
    func load() async {
        if access != .needsPlus { isPlusPromptShown = false }
        if conversationsStatus == .loaded, activeConversationId != nil { return }
        conversationsStatus = .loading
        do {
            let list = try await api.getConversations()
            conversations = list
            conversationsStatus = .loaded
            if activeConversationId == nil {
                if let first = list.first {
                    await select(first.id)
                } else if canAsk {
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

    /// `handleCreateConversation` ("New chat" and "Clear Chat").
    @discardableResult
    func createConversation(toastOnError: String = "Failed to create conversation") async -> Conversation? {
        guard canAsk else {
            showWhyNot()
            return nil
        }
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
            isPlusPromptShown = true
            return nil
        } catch APIError.aiConsentDeclined {
            return nil
        } catch {
            toasts.error(toastOnError, because: error)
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
        guard canAsk, !hasAttemptedLinkReview, !isStreaming else { return }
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
            isPlusPromptShown = true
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

    /// The composer's send button. If it may not be asked, the draft stays put.
    func sendDraft(pageContext: PageContext) {
        guard !isStreaming else { return }
        guard canAsk else {
            showWhyNot()
            return
        }
        let text = draft
        draft = ""
        send(text, pageContext: pageContext)
    }

    func send(_ text: String, pageContext: PageContext) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isStreaming else { return }
        guard canAsk else {
            showWhyNot()
            restoreDraft(message)
            return
        }
        isPlusPromptShown = false
        streamTask = Task { [weak self] in
            await self?.sendInternal(message, pageContext: pageContext)
        }
    }

    /// Puts a message that was not sent (back) in the composer, unless
    /// something else has been typed there since, or the account has signed
    /// out (`reset` cancels the turn).
    private func restoreDraft(_ message: String) {
        if draft.isEmpty, !Task.isCancelled { draft = message }
    }

    /// Takes back the optimistic message of a failed turn.
    private func rollBack(_ request: ConverseRequest, in conversationId: String) async {
        guard let message = request.message else {
            await select(conversationId)
            return
        }
        if conversationDetails[conversationId]?.messages.last?.id.hasPrefix("temp-") == true {
            conversationDetails[conversationId]?.messages.removeLast()
        }
        func timesSent() -> Int {
            messages.filter { $0.role == .user && $0.text == message }.count
        }
        let before = timesSent()
        await select(conversationId)
        // If only the connection was lost, the server may have the message.
        if timesSent() <= before { restoreDraft(message) }
    }

    private func sendInternal(_ message: String, pageContext: PageContext) async {
        var conversationId = activeConversationId
        if conversationId == nil {
            conversationId = await createConversation()?.id
        }
        guard let conversationId else {
            restoreDraft(message)
            return
        }

        // Optimistic user message.
        let temp = Message(id: "temp-\(Int(Date().timeIntervalSince1970 * 1000))", sequenceNumber: -1, createdAt: Date(), role: .user, text: message, isToolUse: false)
        var conv = conversationDetails[conversationId] ?? Conversation(id: conversationId)
        conv.messages.append(temp)
        conversationDetails[conversationId] = conv

        await stream(ConverseRequest(message: message, pageContext: pageContext), in: conversationId)
    }

    /// Runs one `converse` turn and folds the streamed content into the cache.
    private func stream(_ request: ConverseRequest, in conversationId: String) async {
        streamingStatus = .connecting
        streamingResponse = StreamingResponse()
        streamingError = nil

        do {
            for try await event in api.converse(conversationId: conversationId, request) {
                if event.error == true { throw APIError.unknown(APIError.interruptedReplyMessage) }
                if streamingStatus == .connecting { streamingStatus = .streaming }
                streamingResponse.apply(event)
                if let delta = event.toolUseDelta, delta.resolvedStatus == .success {
                    onToolSuccess?(delta.name)
                }
            }
            // Signing out ends the stream like this too, after `reset`.
            guard isStreaming else { return }
            // Append the final content to the local cache (`convertToMessages`).
            var updated = conversationDetails[conversationId] ?? Conversation(id: conversationId)
            updated.messages.append(contentsOf: MessageGrouping.convertToMessages(streamingResponse.content))
            conversationDetails[conversationId] = updated
            streamingStatus = .done
        } catch {
            let e = error as? APIError ?? .unknown(error.localizedDescription)
            if e == .cancelled {
                // Keep whatever streamed so far.
                if !streamingResponse.isEmpty {
                    var updated = conversationDetails[conversationId] ?? Conversation(id: conversationId)
                    updated.messages.append(contentsOf: MessageGrouping.convertToMessages(streamingResponse.content))
                    conversationDetails[conversationId] = updated
                }
                streamingStatus = .idle
            } else if e.isUpgradeRequired {
                streamingStatus = .idle
                isPlusPromptShown = true
                await rollBack(request, in: conversationId)
            } else if e == .aiConsentDeclined {
                streamingStatus = .idle
                await rollBack(request, in: conversationId)
            } else if request.message == nil {
                // A link review: the person sent nothing that could have failed.
                #if DEBUG
                print("Link review failed: \(e)")
                #endif
                streamingStatus = .idle
                await rollBack(request, in: conversationId)
            } else {
                streamingError = e.message
                streamingStatus = .error
                toasts.error("Failed to send message", description: e.message)
                await rollBack(request, in: conversationId)
            }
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
        hasAttemptedLinkReview = false
        draft = ""
        isPlusPromptShown = false
    }
}
