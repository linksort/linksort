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

    func testUpgradeRequired402Mapping() async {
        MockURLProtocol.handler = { _ in
            .init(
                status: 402,
                body: #"{"code":"upgrade_required","feature":"assistant","message":"Upgrade to Linksort Plus to use the AI assistant."}"#.data(using: .utf8)!
            )
        }
        let client = makeClient()
        let unauthorizedCalled = Locked(false)
        client.setUnauthorizedHandler { unauthorizedCalled.set(true) }
        do {
            _ = try await client.createConversation()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .upgradeRequired(feature: "assistant", message: "Upgrade to Linksort Plus to use the AI assistant."))
            XCTAssertEqual(error.status, 402)
            XCTAssertTrue(error.isUpgradeRequired)
            XCTAssertEqual(error.message, "This feature isn't included in your plan.")
        } catch {
            XCTFail("wrong error type \(error)")
        }
        XCTAssertFalse(unauthorizedCalled.get())
    }

    func testConverseSurfacesUpgradeRequired402() async {
        MockURLProtocol.handler = { _ in
            .init(
                status: 402,
                body: #"{"code":"upgrade_required","feature":"assistant","message":"Upgrade to Linksort Plus to use the AI assistant."}"#.data(using: .utf8)!
            )
        }
        let client = makeClient()
        do {
            for try await _ in client.converse(conversationId: "c1", ConverseRequest(message: "hi")) {}
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 402)
            XCTAssertTrue(error.isUpgradeRequired)
        } catch {
            XCTFail("wrong error type \(error)")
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
}
