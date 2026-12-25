import XCTest
@testable import LinksortKit

final class APIClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testSignInPostsCredentialsWithoutAuthHeader() async throws {
        let body = try Fixtures.data("user.json")
        MockURLProtocol.handler = { _ in .init(status: 201, body: body) }
        let client = makeClient(token: nil)
        let user = try await client.signIn(email: "a@b.c", password: "secret1")
        XCTAssertEqual(user.token, "test-token")
        let req = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/users/sessions")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(req.bodyJSON?["email"] as? String, "a@b.c")
    }

    func testAuthenticatedRequestsCarryBearerToken() async throws {
        MockURLProtocol.handler = { _ in .init(status: 200, body: #"{"links":[]}"#.data(using: .utf8)!) }
        let client = makeClient(token: "abc123")
        let links = try await client.getLinks(LinkQuery())
        XCTAssertEqual(links, [])
        let req = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer abc123")
        XCTAssertNil(req.value(forHTTPHeaderField: "X-Csrf-Token"))
    }

    func testFieldErrorMapping() async {
        MockURLProtocol.handler = { _ in .init(status: 400, body: #"{"url":"This link has already been saved."}"#.data(using: .utf8)!) }
        let client = makeClient()
        do {
            _ = try await client.createLink(CreateLinkRequest(url: "https://a.b"))
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 400)
            XCTAssertEqual(error.field("url"), "This link has already been saved.")
            XCTAssertTrue(error.isDuplicateLink)
            XCTAssertEqual(error.message, "This link has already been saved.")
        } catch {
            XCTFail("wrong error type \(error)")
        }
    }

    func testMessageAndFieldErrorMapping() async {
        MockURLProtocol.handler = { _ in .init(status: 400, body: #"{"email":"This email address is not in our records.","message":"Invalid credentials given."}"#.data(using: .utf8)!) }
        let client = makeClient(token: nil)
        do {
            _ = try await client.signIn(email: "x@y.z", password: "secret1")
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.message, "Invalid credentials given.")
            XCTAssertEqual(error.field("email"), "This email address is not in our records.")
            XCTAssertEqual(error.fieldErrors.count, 1)
        } catch {
            XCTFail("wrong error type \(error)")
        }
    }

    func testUnauthorizedInvokesHandler() async {
        MockURLProtocol.handler = { _ in .init(status: 401, body: #"{"message":"Unauthorized"}"#.data(using: .utf8)!) }
        let client = makeClient()
        let flag = Locked(false)
        client.setUnauthorizedHandler { flag.set(true) }
        do {
            _ = try await client.getUser()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertTrue(flag.get())
    }

    func testNoContentResponses() async throws {
        MockURLProtocol.handler = { _ in .init(status: 204, body: Data()) }
        let client = makeClient()
        try await client.deleteUser()
        try await client.signOut()
        XCTAssertEqual(MockURLProtocol.recorded.count, 2)
        XCTAssertEqual(MockURLProtocol.recorded[1].value(forHTTPHeaderField: "X-Csrf-Token"), "ios")
    }

    func testSignUpScrapesCSRFToken() async throws {
        let userBody = try Fixtures.data("user.json")
        MockURLProtocol.handler = { req in
            if req.url?.path == "/sign-up" {
                return .init(status: 200, body: "<html><head><meta name=\"csrf\" content=\"CSRF123\" /></head></html>".data(using: .utf8)!, headers: ["Content-Type": "text/html"])
            }
            return .init(status: 201, body: userBody)
        }
        let client = makeClient(token: nil)
        let user = try await client.signUp(SignUpRequest(email: "a@b.c", firstName: "A", lastName: "", password: "secret1"))
        XCTAssertEqual(user.id, "u1")
        let post = try XCTUnwrap(MockURLProtocol.recorded.last)
        XCTAssertEqual(post.url?.path, "/api/users")
        XCTAssertEqual(post.value(forHTTPHeaderField: "X-Csrf-Token"), "CSRF123")
    }

    func testCSRFExtraction() {
        XCTAssertEqual(CSRFScraper.extractToken(fromHTML: "<meta name=\"csrf\" content=\"abc\" />"), "abc")
        XCTAssertEqual(CSRFScraper.extractToken(fromHTML: "<meta content='xyz' name='csrf'>"), "xyz")
        XCTAssertNil(CSRFScraper.extractToken(fromHTML: "<meta name=\"csrf\" content=\"//CSRF//\" />"))
        XCTAssertNil(CSRFScraper.extractToken(fromHTML: "<p>nothing</p>"))
    }

    func testConverseStreamsEvents() async throws {
        let stream = try Fixtures.data("stream.ndjson")
        MockURLProtocol.handler = { _ in .init(status: 200, body: stream, headers: ["Content-Type": "text/event-stream"]) }
        let client = makeClient()
        var events: [ConverseEvent] = []
        for try await e in client.converse(conversationId: "c1", ConverseRequest(message: "hi", pageContext: PageContext(route: "/", query: ["folder": "root"]))) {
            events.append(e)
        }
        XCTAssertEqual(events.count, 5)
        var acc = StreamingResponse()
        events.forEach { acc.apply($0) }
        XCTAssertEqual(acc.content, [.text("Let me check."), .toolUse(ToolUseChip(id: "t9", name: "create_folder", status: .success)), .text("All set.")])
        XCTAssertEqual(acc.successfulTools, ["create_folder"])
        let req = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertEqual(req.httpMethod, "PUT")
        XCTAssertEqual((req.bodyJSON?["pageContext"] as? [String: Any])?["route"] as? String, "/")
    }

    func testConverseSurfacesHTTPErrors() async {
        MockURLProtocol.handler = { _ in .init(status: 500, body: #"{"message":"Something has gone wrong"}"#.data(using: .utf8)!) }
        let client = makeClient()
        do {
            for try await _ in client.converse(conversationId: "c1", ConverseRequest(message: "hi")) {}
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 500)
            XCTAssertEqual(error.message, "Something has gone wrong")
        } catch {
            XCTFail("wrong error type \(error)")
        }
    }

    private static let upgradeRequiredBody = #"{"code":"upgrade_required","feature":"assistant","message":"Upgrade to Linksort Plus to use the AI assistant."}"#.data(using: .utf8)!

    /// A 402 `upgrade_required` is its own error, reaches the handler once,
    /// and never surfaces the server's message, which tells people to upgrade.
    func testUpgradeRequired402Mapping() async {
        MockURLProtocol.handler = { _ in .init(status: 402, body: APIClientTests.upgradeRequiredBody) }
        let client = makeClient()
        let unauthorizedCalled = Locked(false)
        let upgradeRequiredCalls = Locked(0)
        client.setUnauthorizedHandler { unauthorizedCalled.set(true) }
        client.setUpgradeRequiredHandler { upgradeRequiredCalls.withValue { $0 += 1 } }
        do {
            _ = try await client.createConversation()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .upgradeRequired(feature: "assistant", message: "Upgrade to Linksort Plus to use the AI assistant."))
            XCTAssertEqual(error.status, 402)
            XCTAssertTrue(error.isUpgradeRequired)
            XCTAssertEqual(error.message, "This isn't available right now.")
            XCTAssertEqual(error.localizedDescription, "This isn't available right now.")
            XCTAssertFalse(error.message.localizedCaseInsensitiveContains("upgrade"))
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertFalse(unauthorizedCalled.get())
        XCTAssertEqual(upgradeRequiredCalls.get(), 1)
    }

    func testConverseSurfacesUpgradeRequired402() async {
        MockURLProtocol.handler = { _ in .init(status: 402, body: APIClientTests.upgradeRequiredBody) }
        let client = makeClient()
        let upgradeRequiredCalls = Locked(0)
        client.setUpgradeRequiredHandler { upgradeRequiredCalls.withValue { $0 += 1 } }
        do {
            for try await _ in client.converse(conversationId: "c1", ConverseRequest(message: "hi")) {}
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 402)
            XCTAssertTrue(error.isUpgradeRequired)
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertEqual(upgradeRequiredCalls.get(), 1)
    }

    /// Another kind of 402 is an ordinary server error.
    func testOther402IsNotUpgradeRequired() async {
        MockURLProtocol.handler = { _ in .init(status: 402, body: #"{"message":"Payment required."}"#.data(using: .utf8)!) }
        let client = makeClient()
        let upgradeRequiredCalls = Locked(0)
        client.setUpgradeRequiredHandler { upgradeRequiredCalls.withValue { $0 += 1 } }
        do {
            _ = try await client.createConversation()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(status: 402, fields: ["message": "Payment required."]))
            XCTAssertFalse(error.isUpgradeRequired)
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertEqual(upgradeRequiredCalls.get(), 0)
    }

    /// The web sign-in hands over a bare token; the client can ask whose it
    /// is without the token being stored anywhere first.
    func testGetUserWithAnExplicitTokenDoesNotNeedAStoredOne() async throws {
        let body = try Fixtures.data("user.json")
        MockURLProtocol.handler = { _ in .init(status: 200, body: body) }
        let client = makeClient(token: nil)
        let user = try await client.getUser(token: "from-the-callback")
        XCTAssertEqual(user.id, "u1")
        let req = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/users")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer from-the-callback")
    }

    /// A bad token offered by the web sign-in says nothing about the stored
    /// session, so it must not sign that session out.
    func testGetUserWithABadExplicitTokenDoesNotReportUnauthorized() async {
        MockURLProtocol.handler = { _ in .init(status: 401, body: #"{"message":"Unauthorized"}"#.data(using: .utf8)!) }
        let client = makeClient(token: "stored")
        let unauthorizedCalled = Locked(false)
        client.setUnauthorizedHandler { unauthorizedCalled.set(true) }
        do {
            _ = try await client.getUser(token: "bad")
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertFalse(unauthorizedCalled.get())
    }

    /// The token changes while a request is on its way: someone signed out
    /// (`nil`), or someone else signed in.
    func testAnAnswerAfterTheSessionEndedIsDropped() async throws {
        let body = try Fixtures.data("user.json")
        for next in [nil, "other"] as [String?] {
            for status in [200, 401, 402, 403, 500] {
                let what = "\(status), then \(next ?? "signed out")"
                let keychain = InMemoryKeychain(token: "tok")
                let client = APIClient(baseURL: URL(string: "https://linksort.test")!, session: MockURLProtocol.makeSession(), tokenProvider: keychain)
                let calls = Locked(0)
                client.setUnauthorizedHandler { calls.withValue { $0 += 1 } }
                client.setUpgradeRequiredHandler { calls.withValue { $0 += 1 } }
                client.setAIConsentDeclinedHandler { _ in calls.withValue { $0 += 1 } }
                let code = [402: "upgrade_required", 403: "ai_consent_declined"][status] ?? "other"
                let answer = status == 200 ? body : Data(#"{"code":"\#(code)"}"#.utf8)
                MockURLProtocol.handler = { _ in
                    if let next { keychain.saveToken(next) } else { keychain.deleteToken() }
                    return .init(status: status, body: answer)
                }
                do {
                    _ = try await client.getUser()
                    XCTFail("expected an error: \(what)")
                } catch {
                    XCTAssertEqual(error as? APIError, .cancelled, what)
                }
                keychain.saveToken("tok")
                do {
                    for try await _ in client.converse(conversationId: "c1", ConverseRequest(message: "hi")) {}
                    XCTFail("expected an error in the chat: \(what)")
                } catch {
                    XCTAssertEqual(error as? APIError, .cancelled, "chat: \(what)")
                }
                XCTAssertEqual(calls.get(), 0, what)
            }
        }
    }

    func testImportPocketIsMultipart() async throws {
        MockURLProtocol.handler = { _ in .init(status: 200, body: #"{"imported":12}"#.data(using: .utf8)!) }
        let client = makeClient()
        let n = try await client.importPocket(csv: "title,url\n".data(using: .utf8)!, filename: "p.csv")
        XCTAssertEqual(n, 12)
        let req = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertTrue(req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") ?? false)
        let body = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"p.csv\""))
    }

    // MARK: - AI consent

    func testSetAIConsentPutsTheAnswer() async throws {
        let body = try Fixtures.data("user.json")
        let sent = Locked<[String]>([])
        MockURLProtocol.handler = { req in
            sent.withValue { $0.append("\(req.httpMethod ?? "") \(req.url?.path ?? "")") }
            return .init(status: 200, body: body)
        }
        _ = try await makeClient().setAIConsent(allowed: false)
        XCTAssertEqual(sent.get(), ["PUT /api/users/ai-consent"])
        let encoded = try JSONSerialization.jsonObject(with: APIClient.encoder.encode(AIConsentRequest(allowed: false))) as? [String: Bool]
        XCTAssertEqual(encoded, ["allowed": false])
    }

    func testAIConsentDeclined403IsItsOwnError() async {
        MockURLProtocol.handler = { _ in .init(status: 403, body: Data(#"{"code":"ai_consent_declined","message":"AI is turned off for this account."}"#.utf8)) }
        let client = makeClient()
        let calls = Locked(0)
        client.setAIConsentDeclinedHandler { _ in calls.withValue { $0 += 1 } }
        do {
            _ = try await client.createConversation()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .aiConsentDeclined)
        }
        do {
            for try await _ in client.converse(conversationId: "c1", ConverseRequest(message: "hi")) {}
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? APIError, .aiConsentDeclined)
        }
        XCTAssertEqual(calls.get(), 2)

        // Any other 403 is an ordinary error.
        MockURLProtocol.handler = { _ in .init(status: 403, body: Data(#"{"message":"Forbidden"}"#.utf8)) }
        do { _ = try await client.createConversation() } catch { XCTAssertEqual((error as? APIError)?.status, 403) }
        XCTAssertEqual(calls.get(), 2)
    }
}
