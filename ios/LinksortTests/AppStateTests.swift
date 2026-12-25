import XCTest
import LinksortKit
@testable import Linksort

/// Who gets into the app: every account except one the server says is on the
/// free plan (`User.canUseApp`). These tests run the real `AppState` against a
/// fake server and an in-memory keychain.
@MainActor
final class AppStateTests: XCTestCase {
    private final class FakeProtocol: URLProtocol, @unchecked Sendable {
        /// `nil` fails the request the way a dropped connection does.
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data)?)?
        nonisolated(unsafe) static var recorded: [URLRequest] = []
        /// Seconds to hold a response back, without blocking other requests.
        nonisolated(unsafe) static var delay: ((URLRequest) -> TimeInterval)?
        private static let lock = NSLock()

        static func reset() {
            lock.lock(); defer { lock.unlock() }
            handler = nil
            delay = nil
            recorded = []
        }

        static func count(_ method: String, _ path: String) -> Int {
            lock.lock(); defer { lock.unlock() }
            return recorded.filter { $0.httpMethod == method && $0.url?.path == path }.count
        }

        static func last(_ method: String, _ path: String) -> URLRequest? {
            lock.lock(); defer { lock.unlock() }
            return recorded.last { $0.httpMethod == method && $0.url?.path == path }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            FakeProtocol.lock.lock()
            FakeProtocol.recorded.append(request)
            let handler = FakeProtocol.handler
            let delay = FakeProtocol.delay?(request) ?? 0
            FakeProtocol.lock.unlock()
            let answer = handler?(request) ?? nil
            if delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { self.deliver(answer) }
            } else {
                deliver(answer)
            }
        }

        private func deliver(_ answer: (Int, Data)?) {
            guard let (status, body) = answer else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private let message = "This app is for Linksort Plus members. This account doesn't have Linksort Plus."
    private let upgradeBody = Data(#"{"code":"upgrade_required","feature":"assistant","message":"Upgrade to Linksort Plus to use the AI assistant."}"#.utf8)

    override func setUp() {
        super.setUp()
        FakeProtocol.reset()
    }

    private func makeApp(token: String? = nil) -> (AppState, InMemoryKeychain) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProtocol.self]
        let keychain = InMemoryKeychain(token: token)
        return (AppState(keychain: keychain, session: URLSession(configuration: config)), keychain)
    }

    nonisolated private func json(_ obj: Any) -> Data { try! JSONSerialization.data(withJSONObject: obj) }

    /// A user as the server sends it. `plan: nil` leaves the field out.
    nonisolated private func user(_ id: String = "u1", plan: String? = "plus", token: String = "token-plus") -> Data {
        var u: [String: Any] = ["id": id, "email": "\(id)@example.com", "firstName": "Sam", "token": token, "hasSeenWelcomeTour": true]
        if let plan { u["plan"] = plan }
        return json(["user": u])
    }

    nonisolated private func route(_ req: URLRequest) -> String { "\(req.httpMethod ?? "") \(req.url?.path ?? "")" }

    private func waitUntil(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "timed out waiting until \(what)", file: file, line: line)
    }

    /// Gives stray tasks a moment, for assertions that nothing happened.
    private func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    private func assertTurnedAway(_ app: AppState, _ keychain: InMemoryKeychain, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.session, .signedOut, file: file, line: line)
        XCTAssertEqual(app.signedOutReason, message, file: file, line: line)
        XCTAssertNil(keychain.getToken(), "no token may be left for the extensions", file: file, line: line)
        XCTAssertNil(app.store.user, file: file, line: line)
    }

    private func signedInApp(plan: String? = "plus") async -> (AppState, InMemoryKeychain) {
        let (app, keychain) = makeApp(token: "token-plus")
        FakeProtocol.handler = { [self] _ in (200, user(plan: plan)) }
        await app.bootstrap()
        XCTAssertEqual(app.session, .signedIn)
        return (app, keychain)
    }

    // MARK: - Signing in

    func testFreeAccountIsTurnedAwayByPassword() async throws {
        let (app, keychain) = makeApp()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/users/sessions": return (201, user("u2", plan: "free", token: "token-free"))
            case "DELETE /api/users/sessions": return (204, Data())
            default: return (404, json(["message": "nope"]))
            }
        }
        try await app.signIn(email: "free@example.com", password: "secret1")
        assertTurnedAway(app, keychain)
        // The cookie session the server opened for the attempt is closed.
        await waitUntil("the server session is ended") { FakeProtocol.count("DELETE", "/api/users/sessions") == 1 }
        XCTAssertNil(FakeProtocol.last("DELETE", "/api/users/sessions")?.value(forHTTPHeaderField: "Authorization"))
    }

    func testFreeAccountIsTurnedAwayByWebSignIn() async throws {
        let (app, keychain) = makeApp()
        let tokenStoredDuringCheck = Locked(false)
        FakeProtocol.handler = { [self] req in
            if route(req) == "GET /api/users" {
                tokenStoredDuringCheck.set(keychain.getToken() != nil)
                return (200, user("u2", plan: "free", token: "token-free"))
            }
            return (204, Data())
        }
        let handled = await app.handleOAuthCallback(url: URL(string: "linksort://oauth-callback?token=token-free")!)
        XCTAssertTrue(handled)
        assertTurnedAway(app, keychain)
        XCTAssertFalse(tokenStoredDuringCheck.get(), "the token never reached the Keychain")
        XCTAssertEqual(FakeProtocol.last("GET", "/api/users")?.value(forHTTPHeaderField: "Authorization"), "Bearer token-free")
    }

    func testPlusAccountSignsInByWebSignInAndTheTokenIsStoredOnlyOnceItIsKnownToBePlus() async throws {
        let (app, keychain) = makeApp()
        let tokenStoredDuringCheck = Locked(false)
        FakeProtocol.handler = { [self] req in
            tokenStoredDuringCheck.set(keychain.getToken() != nil)
            return (200, user(plan: "plus"))
        }
        let handled = await app.handleOAuthCallback(url: URL(string: "linksort://oauth-callback?token=token-plus")!)
        XCTAssertTrue(handled)
        XCTAssertFalse(tokenStoredDuringCheck.get())
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertNil(app.signedOutReason)
        XCTAssertEqual(keychain.getToken(), "token-plus")
        XCTAssertEqual(app.store.user?.id, "u1")
    }

    func testAnAccountWhosePlanIsMissingOrUnfamiliarGetsIn() async throws {
        for plan in [nil, "team", ""] as [String?] {
            let (app, keychain) = makeApp()
            FakeProtocol.handler = { [self] _ in (201, user(plan: plan)) }
            try await app.signIn(email: "sam@example.com", password: "secret1")
            XCTAssertEqual(app.session, .signedIn, "plan \(plan ?? "missing")")
            XCTAssertEqual(keychain.getToken(), "token-plus")
            XCTAssertNil(app.signedOutReason)
        }
    }

    func testSigningInWithPlusAfterBeingTurnedAwayClearsTheMessage() async throws {
        let (app, keychain) = makeApp()
        FakeProtocol.handler = { [self] req in
            guard route(req) == "POST /api/users/sessions" else { return (204, Data()) }
            let email = (try? JSONSerialization.jsonObject(with: req.httpBodyStream.map { Data(reading: $0) } ?? req.httpBody ?? Data()) as? [String: Any])?["email"] as? String
            return email == "free@example.com" ? (201, user("u2", plan: "free", token: "token-free")) : (201, user("u1", plan: "plus"))
        }
        try await app.signIn(email: "free@example.com", password: "secret1")
        assertTurnedAway(app, keychain)

        try await app.signIn(email: "plus@example.com", password: "secret1")
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertNil(app.signedOutReason)
        XCTAssertEqual(keychain.getToken(), "token-plus")
        XCTAssertEqual(app.store.user?.id, "u1")
        // The late sign-out request of the refused attempt changes nothing.
        await settle()
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(keychain.getToken(), "token-plus")
    }

    func testTheMessageClearsWhenTheNextAttemptStarts() async throws {
        let (app, _) = makeApp()
        FakeProtocol.handler = { [self] req in
            guard route(req) == "POST /api/users/sessions" else { return (204, Data()) }
            return (201, user("u2", plan: "free", token: "token-free"))
        }
        try await app.signIn(email: "free@example.com", password: "secret1")
        XCTAssertEqual(app.signedOutReason, message)

        FakeProtocol.handler = { [self] _ in (400, json(["message": "Invalid credentials given."])) }
        do {
            try await app.signIn(email: "plus@example.com", password: "wrong")
            XCTFail("expected the sign-in to fail")
        } catch {}
        XCTAssertNil(app.signedOutReason, "a wrong password is not answered with the Plus message")
        XCTAssertEqual(app.session, .signedOut)
    }

    func testSwitchingAccountsByWebSignInCarriesNothingOver() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "GET /api/links": return (200, json(["links": [["id": "a1", "url": "https://example.com/a1", "title": "A's link"]]]))
            case "GET /api/users": return (200, user("u9", plan: "plus", token: "token-other"))
            default: return (204, Data())
            }
        }
        await app.store.fetchLinks(LinkQuery())
        XCTAssertEqual(app.store.links(for: LinkQuery())?.count, 1)

        _ = await app.handleOAuthCallback(url: URL(string: "linksort://oauth-callback?token=token-other")!)
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(app.store.user?.id, "u9")
        XCTAssertEqual(keychain.getToken(), "token-other")
        XCTAssertNil(app.store.links(for: LinkQuery()), "the previous account's links are gone")
    }

    func testABadWebSignInTokenLeavesTheCurrentSessionAlone() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.handler = { [self] _ in (401, json(["message": "Unauthorized"])) }
        _ = await app.handleOAuthCallback(url: URL(string: "linksort://oauth-callback?token=bogus")!)
        await settle()
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(keychain.getToken(), "token-plus")
        XCTAssertNil(app.signedOutReason)
    }

    // MARK: - Losing Plus

    func testAStoredTokenForAnAccountThatIsNowFreeIsClearedAtLaunch() async throws {
        let (app, keychain) = makeApp(token: "token-free")
        FakeProtocol.handler = { [self] req in
            route(req) == "GET /api/users" ? (200, user("u2", plan: "free", token: "token-free")) : (204, Data())
        }
        await app.bootstrap()
        // Already over when the launch check returns: the app itself never shows.
        assertTurnedAway(app, keychain)
        await settle()
        assertTurnedAway(app, keychain)
    }

    func testReturningToTheForegroundSignsOutAnAccountThatIsNowFree() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.handler = { [self] req in
            route(req) == "GET /api/users" ? (200, user(plan: "free")) : (204, Data())
        }
        await app.refreshOnForeground()
        assertTurnedAway(app, keychain)
    }

    func testAnyResponseCarryingAFreeUserEndsTheSession() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.handler = { [self] req in
            route(req) == "PATCH /api/users" ? (200, user(plan: "free")) : (204, Data())
        }
        try await app.store.updateUser(UpdateUserRequest(firstName: "Sam"), toast: nil)
        await waitUntil("the session ends") { app.session == .signedOut }
        assertTurnedAway(app, keychain)
    }

    func testAFailedRefreshLeavesASignedInUserSignedIn() async throws {
        let (app, keychain) = await signedInApp()
        let failures: [(String, (URLRequest) -> (Int, Data)?)] = [
            ("no connection", { _ in nil }),
            ("server error", { [self] _ in (500, json(["message": "Internal server error"])) }),
            ("bad gateway", { _ in (502, Data("<html>Bad gateway</html>".utf8)) }),
            ("unreadable body", { _ in (200, Data("not json".utf8)) }),
            ("an error that mentions the free plan", { [self] _ in (503, json(["user": ["id": "u1", "plan": "free"]])) }),
        ]
        for (name, handler) in failures {
            FakeProtocol.handler = handler
            await app.refreshOnForeground()
            await settle()
            XCTAssertEqual(app.session, .signedIn, name)
            XCTAssertEqual(keychain.getToken(), "token-plus", name)
            XCTAssertNil(app.signedOutReason, name)
            XCTAssertEqual(app.store.user?.plan, "plus", name)
        }
    }

    func testNoConnectionAtLaunchKeepsTheTokenAndOffersARetry() async throws {
        let (app, keychain) = makeApp(token: "token-plus")
        FakeProtocol.handler = { _ in nil }
        await app.bootstrap()
        guard case .offline = app.session else { return XCTFail("expected offline, got \(app.session)") }
        XCTAssertEqual(keychain.getToken(), "token-plus")
        XCTAssertNil(app.signedOutReason)

        // Back online: the same launch path signs in.
        FakeProtocol.handler = { [self] _ in (200, user()) }
        await app.refreshOnForeground()
        XCTAssertEqual(app.session, .signedIn)
    }

    func testA401StillSignsOutWithItsOwnMessage() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.handler = { [self] _ in (401, json(["message": "Unauthorized"])) }
        await app.refreshOnForeground()
        await waitUntil("the session ends") { app.session == .signedOut }
        XCTAssertEqual(app.signedOutReason, "Your session is no longer valid. Please sign in again.")
        XCTAssertNil(keychain.getToken())
    }

    // MARK: - Signing out

    /// The old screens are still fading out when the token is gone, and they
    /// ask for the list and the link again. Nothing may be sent (it would be
    /// refused and flash "Unauthorized"), and the next sign-in still loads.
    func testNoLinksAreFetchedAfterSigningOut() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.handler = { [self] req in
            if route(req) == "POST /api/users/sessions" { return (201, user()) }
            if route(req) == "DELETE /api/users/sessions" { return (204, Data()) }
            guard req.value(forHTTPHeaderField: "Authorization") == "Bearer token-plus" else {
                return (401, json(["message": "Unauthorized"]))
            }
            let link: [String: Any] = ["id": "l1", "url": "https://example.com/l1", "title": "One"]
            return req.url?.path == "/api/links" ? (200, json(["links": [link]])) : (200, json(["link": link]))
        }
        let query = LinkQuery()

        app.signOut()
        await app.store.fetchLinks(query, force: true)
        await app.store.fetchLink(id: "l1")

        XCTAssertEqual(FakeProtocol.count("GET", "/api/links"), 0)
        XCTAssertEqual(FakeProtocol.count("GET", "/api/links/l1"), 0)
        XCTAssertNil(app.store.status(for: query).error, "the list has no error to show")
        XCTAssertNil(app.store.status(forLink: "l1").error, "the link page has no error to show")

        try await app.signIn(email: "sam@example.com", password: "secret1")
        await app.store.fetchLinks(query)
        await app.store.fetchLink(id: "l1")
        XCTAssertEqual(app.store.links(for: query)?.map(\.id), ["l1"])
        XCTAssertEqual(app.store.link(id: "l1")?.title, "One")
    }

    /// A request of the old session can be answered after the next sign-in.
    func testALate401FromTheOldSessionLeavesTheNewOneAlone() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "GET /api/users": return (401, json(["message": "Unauthorized"]))
            case "POST /api/users/sessions": return (201, user("u9", token: "token-other"))
            default: return (204, Data())
            }
        }
        FakeProtocol.delay = { [self] req in route(req) == "GET /api/users" ? 0.6 : 0 }
        let late = Task { @MainActor () -> Bool in
            do {
                _ = try await app.store.refreshUser()
                return false
            } catch {
                return (error as? APIError) == .unauthorized
            }
        }
        await waitUntil("the old session's request is sent") { FakeProtocol.count("GET", "/api/users") == 1 }

        app.signOut()
        try await app.signIn(email: "other@example.com", password: "secret1")
        XCTAssertEqual(keychain.getToken(), "token-other")

        let was401 = await late.value
        XCTAssertTrue(was401)
        await settle()
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(keychain.getToken(), "token-other")
        XCTAssertNil(app.signedOutReason)
    }

    // MARK: - 402 upgrade_required

    func testA402RefreshesTheUserOnceAndSignsOutAnAccountThatIsNowFree() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/conversations": return (402, upgradeBody)
            case "GET /api/users": return (200, user(plan: "free"))
            default: return (204, Data())
            }
        }
        let conversation = await app.chat.createConversation()
        XCTAssertNil(conversation)
        await waitUntil("the session ends") { app.session == .signedOut }
        await settle()
        assertTurnedAway(app, keychain)
        XCTAssertEqual(FakeProtocol.count("GET", "/api/users"), 1, "one refresh")
        XCTAssertEqual(FakeProtocol.count("POST", "/api/conversations"), 1, "no retry")
        XCTAssertTrue(app.toasts.toasts.isEmpty, "the sign-in screen says why; no error on top of it")
    }

    func testA402ForAnAccountThatStillHasPlusShowsANeutralErrorAndStaysSignedIn() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/conversations", "POST /api/conversations/review": return (402, upgradeBody)
            case "GET /api/users": return (200, user(plan: "plus"))
            default: return (204, Data())
            }
        }
        // The refresh is slow enough for the second refusal to arrive meanwhile.
        FakeProtocol.delay = { [self] req in route(req) == "GET /api/users" ? 0.6 : 0 }
        // Two refused requests at once share one refresh.
        async let first = app.chat.createConversation()
        async let second: Void = app.chat.startLinkReviewIfDue(pageContext: PageContext(route: "/", query: [:]))
        _ = await (first, second)
        await waitUntil("the error shows") { !app.toasts.toasts.isEmpty }
        await settle()

        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(keychain.getToken(), "token-plus")
        XCTAssertNil(app.signedOutReason)
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["This isn't available right now."])
        XCTAssertNil(app.toasts.toasts.first?.description)
        XCTAssertEqual(FakeProtocol.count("GET", "/api/users"), 1, "one refresh")
        XCTAssertEqual(FakeProtocol.count("POST", "/api/conversations"), 1, "no retry")
        XCTAssertEqual(FakeProtocol.count("POST", "/api/conversations/review"), 1, "no retry")
    }

    func testSeveralRefusalsInARowAreAnsweredWithOneError() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/conversations": return (402, upgradeBody)
            case "GET /api/users": return (200, user(plan: "plus"))
            default: return (204, Data())
            }
        }
        for attempt in 1...3 {
            _ = await app.chat.createConversation()
            await waitUntil("refusal \(attempt) is looked into") { FakeProtocol.count("GET", "/api/users") == attempt }
            await settle()
        }
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["This isn't available right now."])
        XCTAssertEqual(FakeProtocol.count("POST", "/api/conversations"), 3, "each request is made once")
        XCTAssertEqual(app.session, .signedIn)
    }

    func testA402WhoseRefreshFailsNeverSignsOut() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/links/l1/summarize": return (402, upgradeBody)
            case "GET /api/users": return nil
            default: return (204, Data())
            }
        }
        await app.store.summarize(linkId: "l1")
        await waitUntil("the error shows") { !app.toasts.toasts.isEmpty }
        await settle()
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(keychain.getToken(), "token-plus")
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["This isn't available right now."])
        XCTAssertEqual(FakeProtocol.count("GET", "/api/users"), 1)
        XCTAssertEqual(FakeProtocol.count("POST", "/api/links/l1/summarize"), 1)
    }

    func testARefusedChatMessageIsTakenBackWithoutTheServersWording() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.reset()
        let conversation: [String: Any] = ["id": "c1", "userId": "u1", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": []]
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "GET /api/conversations": return (200, json(["conversations": [conversation]]))
            case "GET /api/conversations/c1": return (200, json(["conversation": conversation]))
            case "PUT /api/conversations/c1/converse": return (402, upgradeBody)
            case "GET /api/users": return (200, user(plan: "plus"))
            default: return (204, Data())
            }
        }
        await app.chat.load()
        app.chat.send("Tidy my links", pageContext: PageContext(route: "/", query: [:]))
        await waitUntil("the error shows") { !app.toasts.toasts.isEmpty }
        await settle()
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["This isn't available right now."])
        XCTAssertTrue(app.chat.messages.isEmpty, "the optimistic message is rolled back")
        XCTAssertFalse(app.chat.isStreaming)
        XCTAssertEqual(FakeProtocol.count("PUT", "/api/conversations/c1/converse"), 1, "no retry")
        for toast in app.toasts.toasts {
            XCTAssertFalse("\(toast.title) \(toast.description ?? "")".localizedCaseInsensitiveContains("upgrade"))
        }
    }
}

private extension Data {
    /// URLSession hands a URLProtocol the request body as a stream.
    init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        let size = 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let n = stream.read(buffer, maxLength: size)
            if n <= 0 { break }
            append(buffer, count: n)
        }
    }
}
