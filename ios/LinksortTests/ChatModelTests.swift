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

    private func makeChat(toasts: ToastCenter = ToastCenter()) -> ChatModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProtocol.self]
        let api = APIClient(baseURL: URL(string: "https://linksort.test")!, session: URLSession(configuration: config), tokenProvider: InMemoryKeychain(token: "t"))
        return ChatModel(api: api, toasts: toasts)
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

    func testAssistantDisabledSkipsCreationAndLinkReviewButReadsExisting() async {
        let toasts = ToastCenter()
        let chat = makeChat(toasts: toasts)
        chat.isAssistantEnabled = { false }
        let stamp = "2024-09-04T18:21:07Z"
        var postCalls: [String] = []
        FakeProtocol.handler = { [self] req in
            if req.httpMethod == "POST" { postCalls.append(req.url!.path) }
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"):
                return (200, json(["conversations": [["id": "old", "createdAt": stamp, "updatedAt": stamp, "length": 1, "messages": []]]]))
            case ("GET", "/api/conversations/old"):
                return (200, json(["conversation": ["id": "old", "createdAt": stamp, "updatedAt": stamp, "length": 1, "messages": [["id": "m", "role": "user", "text": "hi", "createdAt": stamp, "sequenceNumber": 0, "isToolUse": false]]]]))
            default:
                return (404, Data())
            }
        }
        await chat.load()
        XCTAssertEqual(chat.activeConversationId, "old")
        XCTAssertEqual(chat.messages.count, 1)

        let created = await chat.createConversation()
        XCTAssertNil(created)
        await chat.startLinkReviewIfDue(pageContext: PageContext(route: "/"))
        XCTAssertTrue(postCalls.isEmpty)
        XCTAssertTrue(toasts.toasts.isEmpty)
    }

    func testAssistantDisabledWithNoConversationsDoesNotCreateOne() async {
        let chat = makeChat()
        chat.isAssistantEnabled = { false }
        var createdConversation = false
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"):
                return (200, json(["conversations": []]))
            case ("POST", "/api/conversations"):
                createdConversation = true
                return (402, json(["code": "upgrade_required", "feature": "assistant", "message": "Upgrade to Linksort Plus."]))
            default:
                return (404, Data())
            }
        }
        await chat.load()
        XCTAssertFalse(createdConversation)
        XCTAssertNil(chat.activeConversationId)
        XCTAssertEqual(chat.conversationsStatus, .loaded)
        XCTAssertEqual(chat.activeStatus, .idle)
    }

    func testConverse402PreservesDraftAndPostsNoToast() async throws {
        let toasts = ToastCenter()
        let chat = makeChat(toasts: toasts)
        let stamp = "2024-09-04T18:21:07Z"
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/conversations"):
                return (200, json(["conversations": [["id": "c1", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": []]]]))
            case ("GET", "/api/conversations/c1"):
                return (200, json(["conversation": ["id": "c1", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": []]]))
            case ("PUT", "/api/conversations/c1/converse"):
                return (402, json(["code": "upgrade_required", "feature": "assistant", "message": "Upgrade to Linksort Plus to use the AI assistant."]))
            default:
                return (404, Data())
            }
        }
        await chat.load()
        chat.draft = "Summarize my links"
        chat.send("Summarize my links", pageContext: PageContext(route: "/"))
        for _ in 0..<100 where !chat.isAssistantRestricted || !chat.messages.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(chat.isAssistantRestricted)
        XCTAssertEqual(chat.draft, "Summarize my links")
        XCTAssertEqual(chat.streamingStatus, .idle)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(toasts.toasts.isEmpty)
    }
}
