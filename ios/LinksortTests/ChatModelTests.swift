import XCTest
import LinksortKit
@testable import Linksort

@MainActor
final class ChatModelTests: XCTestCase {
    private final class FakeProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let (status, body) = FakeProtocol.handler?(request) ?? (500, Data())
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func makeChat(access: @escaping @MainActor () -> AIAccess = { .allowed }) -> ChatModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProtocol.self]
        let api = APIClient(baseURL: URL(string: "https://linksort.test")!, session: URLSession(configuration: config), tokenProvider: InMemoryKeychain(token: "t"))
        return ChatModel(api: api, toasts: ToastCenter(), access: access)
    }

    private func json(_ obj: Any) -> Data { try! JSONSerialization.data(withJSONObject: obj) }

    func testLoadCreatesConversationWhenNoneExistAndStreamsReply() async throws {
        let chat = makeChat()
        let conv: [String: Any] = ["id": "c1", "userId": "u", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": []]
        let stream = """
        {"textDelta":"Hello "}
        {"toolUseDelta":{"id":"t1","name":"create_folder","type":"request"}}
        {"toolUseDelta":{"id":"t1","name":"create_folder","type":"response","status":"success"}}
        {"textDelta":"done"}

        """
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"): return (200, json(["conversations": []]))
            case ("POST", "/api/conversations"): return (201, json(["conversation": conv]))
            case ("PUT", "/api/conversations/c1/converse"): return (200, Data(stream.utf8))
            default: return (404, json(["message": "nope"]))
            }
        }
        var successes: [String] = []
        chat.onToolSuccess = { successes.append($0) }

        await chat.load()
        XCTAssertEqual(chat.activeConversationId, "c1")
        XCTAssertEqual(chat.messages.count, 0)

        chat.send("Make a folder", pageContext: PageContext(route: "/", query: [:]))
        // Wait for the stream to finish.
        for _ in 0..<100 where chat.streamingStatus != .done {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(chat.streamingStatus, .done)
        XCTAssertEqual(successes, ["create_folder"])

        let bubbles = MessageGrouping.groupMessages(chat.messages)
        XCTAssertEqual(bubbles.count, 2)
        XCTAssertEqual(bubbles[0].role, .user)
        XCTAssertEqual(bubbles[0].text, "Make a folder")
        XCTAssertEqual(bubbles[1].content, [
            .text("Hello "),
            .toolUse(ToolUseChip(id: "t1", name: "create_folder", status: .success)),
            .text("done"),
        ])
    }

    func testClearChatCreatesNewConversation() async {
        let chat = makeChat()
        var counter = 0
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"):
                return (200, json(["conversations": [["id": "old", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 1, "messages": []]]]))
            case ("GET", "/api/conversations/old"):
                return (200, json(["conversation": ["id": "old", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 1, "messages": [["id": "m", "role": "user", "text": "hi", "createdAt": "2024-09-04T18:21:07Z", "sequenceNumber": 0, "isToolUse": false]]]]))
            case ("POST", "/api/conversations"):
                counter += 1
                return (201, json(["conversation": ["id": "new\(counter)", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": []]]))
            default:
                return (404, Data())
            }
        }
        await chat.load()
        XCTAssertEqual(chat.activeConversationId, "old")
        XCTAssertEqual(chat.messages.count, 1)
        _ = await chat.createConversation()
        XCTAssertEqual(chat.activeConversationId, "new1")
        XCTAssertEqual(chat.messages.count, 0)
        XCTAssertEqual(chat.conversations.first?.id, "new1")
    }

    func testLinkReviewStartsConversationAndStreamsWithoutUserBubble() async throws {
        let chat = makeChat()
        let stamp = "2024-09-04T18:21:07Z"
        var converseBodies: [[String: Any]] = []
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"):
                return (200, json(["conversations": [["id": "old", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": []]]]))
            case ("GET", "/api/conversations/old"):
                return (200, json(["conversation": ["id": "old", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": []]]))
            case ("POST", "/api/conversations/review"):
                return (201, json(["conversation": ["id": "rev", "kind": "link_review", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": []], "newLinkCount": 3]))
            case ("PUT", "/api/conversations/rev/converse"):
                if let body = req.httpBody ?? req.httpBodyStream.map({ s in
                    s.open(); defer { s.close() }
                    var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
                    while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n > 0 { d.append(buf, count: n) } else { break } }
                    return d
                }), let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    converseBodies.append(obj)
                }
                return (200, Data("{\"textDelta\":\"You saved 3 links. Create a folder?\\n\\n```choices\\nYes\\nNo\\n```\"}\n".utf8))
            default:
                return (404, Data())
            }
        }
        var started = 0
        chat.onLinkReviewStarted = { started += 1 }

        await chat.load()
        XCTAssertEqual(chat.activeConversationId, "old")

        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertEqual(chat.streamingStatus, .done)
        XCTAssertEqual(started, 1)
        XCTAssertEqual(chat.activeConversationId, "rev")
        XCTAssertEqual(chat.conversations.first?.kind, Conversation.kindLinkReview)
        XCTAssertEqual(converseBodies.count, 1)
        XCTAssertEqual(converseBodies[0]["trigger"] as? String, "link_review")
        XCTAssertNil(converseBodies[0]["message"])

        // Only the assistant's reply is shown, with live choices.
        let bubbles = MessageGrouping.groupMessages(chat.messages)
        XCTAssertEqual(bubbles.map(\.role), [.assistant])
        XCTAssertEqual(bubbles[0].choices, ["Yes", "No"])
        XCTAssertEqual(bubbles[0].displayContent, [.text("You saved 3 links. Create a folder?")])

        // One attempt per foreground session.
        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertEqual(started, 1)
        chat.resetLinkReviewAttempt()
        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertEqual(started, 2)
    }

    func testLinkReviewNoContentIsNoop() async {
        let chat = makeChat()
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"): return (200, json(["conversations": []]))
            case ("POST", "/api/conversations"): return (201, json(["conversation": ["id": "c1", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": []]]))
            case ("POST", "/api/conversations/review"): return (204, Data())
            default: return (404, Data())
            }
        }
        var started = 0
        chat.onLinkReviewStarted = { started += 1 }
        await chat.load()
        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertEqual(started, 0)
        XCTAssertEqual(chat.activeConversationId, "c1")
        XCTAssertEqual(chat.streamingStatus, .idle)
        XCTAssertTrue(chat.messages.isEmpty)
    }

    // MARK: - Without the assistant

    /// Old chats stay readable, and nothing is started on the account's behalf.
    func testWithoutTheAssistantOldChatsLoadAndNothingIsStarted() async {
        let chat = makeChat(access: { .needsPlus })
        let stamp = "2024-09-04T18:21:07Z"
        var requests: [String] = []
        var list: [[String: Any]] = []
        FakeProtocol.handler = { [self] req in
            requests.append("\(req.httpMethod ?? "") \(req.url!.path)")
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"): return (200, json(["conversations": list]))
            case ("GET", "/api/conversations/old"):
                return (200, json(["conversation": ["id": "old", "createdAt": stamp, "updatedAt": stamp, "length": 1, "messages": [["id": "m", "role": "user", "text": "hi", "createdAt": stamp, "sequenceNumber": 0, "isToolUse": false]]]]))
            default: return (402, json(["code": "upgrade_required", "feature": "assistant", "message": "Upgrade"]))
            }
        }
        // No chats yet: none is created.
        await chat.load()
        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertNil(chat.activeConversationId)
        XCTAssertEqual(chat.conversationsStatus, .loaded)

        list = [["id": "old", "createdAt": stamp, "updatedAt": stamp, "length": 1, "messages": []]]
        await chat.load()
        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertEqual(chat.messages.map(\.text), ["hi"])
        XCTAssertFalse(chat.isPlusPromptShown, "opening the chat doesn't bring up the prompt")
        XCTAssertEqual(requests, ["GET /api/conversations", "GET /api/conversations", "GET /api/conversations/old"])
    }

    func testWithoutTheAssistantSendingKeepsTheDraftAndShowsThePrompt() async {
        var access = AIAccess.needsPlus
        let chat = makeChat(access: { access })
        var requests = 0
        FakeProtocol.handler = { _ in requests += 1; return (500, Data()) }

        chat.draft = "Tidy my links"
        chat.sendDraft(pageContext: PageContext(route: "/"))
        XCTAssertTrue(chat.isPlusPromptShown)
        XCTAssertEqual(chat.draft, "Tidy my links")

        let created = await chat.createConversation()
        XCTAssertNil(created)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests, 0)
        XCTAssertFalse(chat.isStreaming)

        // With Plus, the prompt goes and the draft can be sent.
        access = .allowed
        await chat.load()
        XCTAssertFalse(chat.isPlusPromptShown)
        XCTAssertEqual(chat.draft, "Tidy my links")
    }

    // MARK: - A turn that fails

    private func conversation(messages: [String] = []) -> Data {
        let stamp = "2024-09-04T18:21:07Z"
        return json(["conversation": ["id": "c1", "createdAt": stamp, "updatedAt": stamp, "length": messages.count, "messages": messages.enumerated().map { i, text in
            ["id": "m\(i)", "role": "user", "text": text, "createdAt": stamp, "sequenceNumber": i, "isToolUse": false] as [String: Any]
        }] as [String: Any]])
    }

    /// Sends "Tidy my links" in a chat where that was already said once. The
    /// turn answers `failure`; afterwards the server has `messages`.
    private func sendAndFail(_ failure: (Int, String) = (500, #"{"message":"Oops"}"#), typing newer: String? = nil, savedAfterwards messages: [String]) async -> ChatModel {
        let chat = makeChat()
        var turns = 0
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("POST", "/api/conversations"): return (201, conversation())
            case ("GET", "/api/conversations/c1"): return (200, conversation(messages: turns == 0 ? ["Tidy my links"] : messages))
            case ("PUT", "/api/conversations/c1/converse"):
                turns += 1
                return (failure.0, Data(failure.1.utf8))
            default: return (404, Data())
            }
        }
        _ = await chat.createConversation()
        await chat.select("c1")
        chat.draft = "Tidy my links"
        chat.sendDraft(pageContext: PageContext(route: "/"))
        XCTAssertEqual(chat.draft, "", "on its way")
        if let newer { chat.draft = newer }
        for _ in 0..<100 where chat.streamingStatus != .error { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(chat.toasts.toasts.map(\.title), ["Failed to send message"])
        XCTAssertEqual(chat.messages.compactMap(\.text), messages, "the optimistic message is rolled back")
        return chat
    }

    func testAFailedMessageGoesBackToTheComposer() async {
        let chat = await sendAndFail(savedAfterwards: ["Tidy my links"])
        XCTAssertEqual(chat.draft, "Tidy my links")
    }

    /// The status is 200 by the time a reply fails halfway, so the last line
    /// says so.
    func testAReplyThatFailsHalfwayIsAFailedMessage() async {
        let chat = await sendAndFail((200, #"{"textDelta":"Half a rep"}"# + "\n" + #"{"error":true}"# + "\n"), savedAfterwards: ["Tidy my links"])
        XCTAssertEqual(chat.draft, "Tidy my links")
        XCTAssertEqual(chat.streamingError, APIError.interruptedReplyMessage)
        XCTAssertTrue(chat.streamingResponse.isEmpty)
    }

    /// The person didn't ask for the review, so there is nothing to tell them.
    func testALinkReviewThatFailsShowsNoError() async {
        let interrupted = #"{"textDelta":"You saved"}"# + "\n" + #"{"error":true}"# + "\n"
        for (status, body) in [(200, interrupted), (500, #"{"message":"Oops"}"#)] {
            let chat = makeChat()
            var turns = 0
            FakeProtocol.handler = { [self] req in
                switch (req.httpMethod, req.url!.path) {
                case ("POST", "/api/conversations/review"):
                    var review = try! JSONSerialization.jsonObject(with: conversation()) as! [String: Any]
                    review["newLinkCount"] = 3
                    return (201, json(review))
                case ("GET", "/api/conversations/c1"): return (200, conversation())
                case ("PUT", "/api/conversations/c1/converse"):
                    turns += 1
                    return (status, Data(body.utf8))
                default: return (404, Data())
                }
            }
            await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
            XCTAssertEqual(turns, 1, "\(status)")
            XCTAssertTrue(chat.toasts.toasts.isEmpty, "\(status)")
            XCTAssertNil(chat.streamingError, "\(status)")
            XCTAssertEqual(chat.streamingStatus, .idle, "\(status)")
            XCTAssertTrue(chat.streamingResponse.isEmpty, "\(status)")
            XCTAssertEqual(chat.activeConversationId, "c1", "\(status)")
            XCTAssertTrue(chat.messages.isEmpty, "\(status)")
            XCTAssertEqual(chat.draft, "", "\(status)")
        }
    }

    func testAFailedMessageDoesNotReplaceWhatWasTypedSince() async {
        let chat = await sendAndFail(typing: "Never mind", savedAfterwards: ["Tidy my links"])
        XCTAssertEqual(chat.draft, "Never mind")
    }

    /// The connection can drop after the server got the message.
    func testAMessageThatTheServerHasDoesNotGoBackToTheComposer() async {
        let chat = await sendAndFail(savedAfterwards: ["Tidy my links", "Tidy my links"])
        XCTAssertEqual(chat.draft, "")
    }

    func testAMessageGoesBackToTheComposerWhenNoChatCanBeCreated() async {
        let chat = makeChat()
        FakeProtocol.handler = { _ in (500, Data()) }
        chat.draft = "Tidy my links"
        chat.sendDraft(pageContext: PageContext(route: "/"))
        for _ in 0..<100 where chat.toasts.toasts.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(chat.draft, "Tidy my links")
        XCTAssertFalse(chat.isPlusPromptShown)
    }

    // MARK: - AI consent

    /// Opening the chat, a link review, "New chat", the composer and a choice:
    /// none of them reaches an AI endpoint before "Allow".
    func testNothingIsAskedOfTheAssistantBeforeAIIsAllowed() async {
        for blocked in [AIAccess.unanswered, .declined] {
            var access = blocked
            let chat = makeChat(access: { access })
            var requests: [String] = []
            let conversation: [String: Any] = ["id": "c1", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": [[String: Any]]()]
            FakeProtocol.handler = { [self] req in
                requests.append("\(req.httpMethod!) \(req.url!.path)")
                if req.httpMethod == "GET" { return (200, json(["conversations": [[String: Any]]()])) }
                return req.url!.path.hasSuffix("/review") ? (204, Data()) : (201, json(["conversation": conversation]))
            }
            let page = PageContext(route: "/")
            await chat.load()
            await chat.startLinkReviewIfDue(pageContext: page)
            _ = await chat.createConversation()
            chat.draft = "Tidy my links"
            chat.sendDraft(pageContext: page)
            XCTAssertEqual(chat.draft, "Tidy my links")
            chat.draft = ""
            chat.send("Yes, do it", pageContext: page)
            XCTAssertEqual(chat.draft, "Yes, do it")
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(requests, ["GET /api/conversations"], "\(blocked)")
            XCTAssertFalse(chat.isPlusPromptShown, "the account has Plus")

            // Allowed: the chat starts, and the review wasn't used up.
            access = .allowed
            requests = []
            await chat.load()
            await chat.startLinkReviewIfDue(pageContext: page)
            XCTAssertEqual(requests.filter { $0.hasPrefix("POST") }, ["POST /api/conversations", "POST /api/conversations/review"])
            XCTAssertEqual(chat.activeConversationId, "c1")
            XCTAssertEqual(chat.draft, "Yes, do it")
        }
    }
}
