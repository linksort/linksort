import XCTest
import LinksortKit
@testable import Linksort

/// Signing in, staying signed in and signing out, for free and Plus accounts
/// alike. These tests run the real `AppState` against a fake server and an
/// in-memory keychain.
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

        /// `route` is a method and a path, such as "GET /api/users".
        static func count(_ route: String) -> Int {
            let parts = route.split(separator: " ")
            return count(String(parts[0]), String(parts[1]))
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

    /// A user as the server sends it, with every feature or none depending on
    /// the plan. `plan: nil` leaves both fields out.
    nonisolated private func user(_ id: String = "u1", plan: String? = "plus", token: String = "token-plus", aiAllowed: Bool? = true, answeredAt: String = "2026-01-02T03:04:05Z", seenTour: Bool = true, fields: [String: Any] = [:]) -> Data {
        var u: [String: Any] = ["id": id, "email": "\(id)@example.com", "firstName": "Sam", "token": token, "hasSeenWelcomeTour": seenTour, "updatedAt": "2026-01-02T03:04:05Z"]
        if let plan {
            let has = plan != "free"
            u["plan"] = plan
            u["features"] = ["assistant": has, "autoTags": has, "summaries": has]
        }
        if let aiAllowed { u["aiConsent"] = ["allowed": aiAllowed, "answeredAt": answeredAt] as [String: Any] }
        u.merge(fields) { $1 }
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

    private func assertSignedInAsFree(_ app: AppState, _ keychain: InMemoryKeychain, token: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.session, .signedIn, file: file, line: line)
        XCTAssertNil(app.signedOutReason, file: file, line: line)
        XCTAssertEqual(keychain.getToken(), token, "the extensions can save", file: file, line: line)
        XCTAssertEqual(app.store.user?.features, UserFeatures.none, file: file, line: line)
        XCTAssertFalse(app.chat.canAsk, file: file, line: line)
    }

    private func signedInApp(plan: String? = "plus") async -> (AppState, InMemoryKeychain) {
        let (app, keychain) = makeApp(token: "token-plus")
        FakeProtocol.handler = { [self] _ in (200, user(plan: plan)) }
        await app.bootstrap()
        XCTAssertEqual(app.session, .signedIn)
        return (app, keychain)
    }

    // MARK: - Signing in

    func testFreeAccountSignsInByPassword() async throws {
        let (app, keychain) = makeApp()
        FakeProtocol.handler = { [self] _ in (201, user("u2", plan: "free", token: "token-free")) }
        try await app.signIn(email: "free@example.com", password: "secret1")
        await settle()
        assertSignedInAsFree(app, keychain, token: "token-free")
        XCTAssertEqual(FakeProtocol.count("DELETE", "/api/users/sessions"), 0)
    }

    func testSignUpSignsTheNewAccountIn() async throws {
        let (app, keychain) = makeApp()
        let new: [String: Any] = ["id": "u3", "email": "new@example.com", "firstName": "Ada", "token": "token-new", "hasSeenWelcomeTour": false, "plan": "free", "features": ["assistant": false, "autoTags": false, "summaries": false]]
        FakeProtocol.handler = { [self] req in
            route(req) == "GET /sign-up" ? (200, Data(#"<meta name="csrf" content="csrf-1" />"#.utf8)) : (201, json(["user": new]))
        }
        try await app.signUp(SignUpRequest(email: "new@example.com", firstName: "Ada", lastName: "", password: "secret1"))
        assertSignedInAsFree(app, keychain, token: "token-new")
        XCTAssertTrue(app.shouldShowTour)
        XCTAssertEqual(FakeProtocol.last("POST", "/api/users")?.value(forHTTPHeaderField: "X-Csrf-Token"), "csrf-1")
    }

    func testRefusedSignUpStaysSignedOut() async throws {
        let (app, keychain) = makeApp()
        await app.bootstrap()
        let taken = "This email has already been registered."
        FakeProtocol.handler = { [self] req in
            route(req) == "GET /sign-up" ? (200, Data(#"<meta name="csrf" content="csrf-1" />"#.utf8)) : (400, json(["email": taken]))
        }
        do {
            try await app.signUp(SignUpRequest(email: "a@example.com", firstName: "Ada", lastName: "", password: "secret1"))
            XCTFail("expected an error")
        } catch let e as APIError {
            XCTAssertEqual(e.field("email"), taken)
        }
        XCTAssertEqual(app.session, .signedOut)
        XCTAssertFalse(keychain.hasToken())
    }

    func testOnlyErrorsAboutWhatWasTypedShowUnderEmail() {
        let refused = APIError.server(status: 400, fields: ["message": "Invalid credentials given."])
        XCTAssertEqual(refused.emailFieldError, "Invalid credentials given.")
        XCTAssertNil(refused.formError)
        let taken = APIError.server(status: 400, fields: ["email": "This email has already been registered."])
        XCTAssertEqual(taken.emailFieldError, "This email has already been registered.")
        XCTAssertNil(taken.formError)

        for error in [APIError.network("Offline."), .unknown("Offline."), .server(status: 502, fields: ["message": "Offline."])] {
            XCTAssertNil(error.emailFieldError)
            XCTAssertEqual(error.formError, "Offline.")
        }
    }

    func testFreeAccountSignsInByWebSignIn() async throws {
        let (app, keychain) = makeApp()
        FakeProtocol.handler = { [self] _ in (200, user("u2", plan: "free", token: "token-free")) }
        let handled = await app.handleOAuthCallback(url: URL(string: "linksort://oauth-callback?token=token-free")!)
        XCTAssertTrue(handled)
        assertSignedInAsFree(app, keychain, token: "token-free")
        XCTAssertEqual(FakeProtocol.last("GET", "/api/users")?.value(forHTTPHeaderField: "Authorization"), "Bearer token-free")
    }

    func testWebSignInStoresTheTokenOnlyOnceTheServerHasAcceptedIt() async throws {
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

    func testTheSignedOutMessageClearsWhenTheNextAttemptStarts() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.handler = { [self] _ in (401, json(["message": "Unauthorized"])) }
        await app.refreshOnForeground()
        await waitUntil("the session ends") { app.signedOutReason != nil }

        FakeProtocol.handler = { [self] _ in (400, json(["message": "Invalid credentials given."])) }
        do {
            try await app.signIn(email: "plus@example.com", password: "wrong")
            XCTFail("expected the sign-in to fail")
        } catch {}
        XCTAssertNil(app.signedOutReason)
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

    func testAStoredTokenForAnAccountThatIsNowFreeStillOpensTheApp() async throws {
        let (app, keychain) = makeApp(token: "token-free")
        FakeProtocol.handler = { [self] _ in (200, user("u2", plan: "free", token: "token-free")) }
        await app.bootstrap()
        await settle()
        assertSignedInAsFree(app, keychain, token: "token-free")
    }

    func testReturningToTheForegroundAfterLosingPlusStaysSignedIn() async throws {
        let (app, keychain) = await signedInApp()
        XCTAssertTrue(app.chat.canAsk)
        FakeProtocol.handler = { [self] _ in (200, user(plan: "free")) }
        await app.refreshOnForeground()
        await settle()
        assertSignedInAsFree(app, keychain, token: "token-plus")

        // And back again.
        FakeProtocol.handler = { [self] _ in (200, user(plan: "plus")) }
        await app.refreshOnForeground()
        XCTAssertTrue(app.chat.canAsk)
    }

    func testAMutationThatReturnsAFreeUserStaysSignedIn() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.handler = { [self] _ in (200, user(plan: "free")) }
        try await app.store.updateUser(UpdateUserRequest(firstName: "Sam"), toast: nil)
        await settle()
        assertSignedInAsFree(app, keychain, token: "token-plus")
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
        let late = Task { @MainActor () -> APIError? in
            do {
                _ = try await app.store.refreshUser()
                return nil
            } catch {
                return error as? APIError
            }
        }
        await waitUntil("the old session's request is sent") { FakeProtocol.count("GET", "/api/users") == 1 }

        app.signOut()
        try await app.signIn(email: "other@example.com", password: "secret1")
        XCTAssertEqual(keychain.getToken(), "token-other")

        let error = await late.value
        XCTAssertEqual(error, .cancelled, "the answer is dropped")
        await settle()
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(keychain.getToken(), "token-other")
        XCTAssertNil(app.signedOutReason)
    }

    /// Sends requests that are answered with `outcome` only once their session
    /// is over, and checks that nothing of the answers is left in the app.
    private func answerLate(_ outcome: (Int, Data)?, _ what: String, afterSigningInAs next: String?) async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.reset()
        let stamp = "2024-09-04T18:21:07Z"
        let link: [String: Any] = ["id": "a1", "url": "https://example.com/a1", "title": "A's link"]
        let conversation: [String: Any] = ["id": "c1", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": [[String: Any]]()]
        let answers = [
            "GET /api/users": user(),
            "POST /api/folders": user(),
            "GET /api/links": json(["links": [link]]),
            "POST /api/conversations": json(["conversation": conversation]),
            "POST /api/conversations/review": json(["conversation": conversation, "newLinkCount": 3] as [String: Any]),
        ]
        FakeProtocol.handler = { [self] req in
            let route = self.route(req)
            if route == "POST /api/users/sessions" { return (201, user(next ?? "", token: "token-other")) }
            guard let body = answers[route] else { return (204, Data()) }
            guard let outcome else { return nil }
            return outcome.0 == 200 ? (200, body) : outcome
        }
        FakeProtocol.delay = { [self] req in answers[route(req)] == nil ? 0 : 0.6 }
        let late = [
            Task { @MainActor in _ = try? await app.store.refreshUser() },
            Task { @MainActor in _ = try? await app.store.createFolder(name: "Late") },
            Task { @MainActor in await app.store.fetchLinks(LinkQuery()) },
            Task { @MainActor in _ = await app.chat.createConversation() },
            Task { @MainActor in await app.chat.startLinkReviewIfDue(pageContext: PageContext(route: "/", query: [:])) },
        ]
        await waitUntil("the requests are sent") { answers.keys.allSatisfy { sent in FakeProtocol.count(sent) == 1 } }

        app.signOut()
        if next != nil { try await app.signIn(email: "other@example.com", password: "secret1") }
        let toasts = app.toasts.toasts
        for task in late { await task.value }
        await settle()

        XCTAssertEqual(app.session, next == nil ? .signedOut : .signedIn, what)
        XCTAssertEqual(keychain.getToken(), next == nil ? nil : "token-other", what)
        XCTAssertNil(app.signedOutReason, what)
        XCTAssertEqual(app.store.user?.id, next, what)
        XCTAssertFalse(AIConsentRecord().allowsAI(token: "token-plus"), what)
        XCTAssertNil(app.store.links(for: LinkQuery()), what)
        XCTAssertNil(app.store.status(for: LinkQuery()).error, what)
        XCTAssertTrue(app.chat.conversations.isEmpty, what)
        XCTAssertNil(app.chat.activeConversationId, what)
        XCTAssertFalse(app.chat.isPlusPromptShown, what)
        XCTAssertEqual(app.toasts.toasts, toasts, what)
    }

    private var lateOutcomes: [(what: String, answer: (Int, Data)?)] {
        [("success", (200, Data())), ("402", (402, upgradeBody)), ("500", (500, Data())), ("no connection", nil)]
    }

    func testLateAnswersDoNotReachTheNextAccount() async throws {
        for outcome in lateOutcomes {
            try await answerLate(outcome.answer, outcome.what, afterSigningInAs: "u9")
        }
    }

    func testLateAnswersAfterSigningOutAreDropped() async throws {
        for outcome in lateOutcomes {
            try await answerLate(outcome.answer, outcome.what, afterSigningInAs: nil)
        }
    }

    /// Signing out cancels a reply on its way, and the chat it was for doesn't
    /// come back.
    func testSigningOutDuringAReplyLeavesNoChat() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.reset()
        let stamp = "2024-09-04T18:21:07Z"
        let conversation: [String: Any] = ["id": "c1", "createdAt": stamp, "updatedAt": stamp, "length": 0, "messages": [[String: Any]]()]
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/conversations": return (201, json(["conversation": conversation]))
            case "PUT /api/conversations/c1/converse": return (200, Data(#"{"textDelta":"Hello"}"#.utf8))
            default: return (204, Data())
            }
        }
        FakeProtocol.delay = { [self] req in route(req) == "PUT /api/conversations/c1/converse" ? 0.3 : 0 }
        app.chat.send("Tidy my links", pageContext: PageContext(route: "/", query: [:]))
        await waitUntil("the message is on its way") { FakeProtocol.count("PUT /api/conversations/c1/converse") == 1 }
        app.signOut()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(app.chat.streamingStatus, .idle)
        XCTAssertTrue(app.chat.conversationDetails.isEmpty)
    }

    // MARK: - The token changes during launch

    /// The Share and Safari extensions use the same Keychain item, so it can
    /// change before the first answer arrives, whatever that answer is.
    func testLaunchGoesOnWhenTheTokenChanges() async {
        for status in [200, 401] {
            for replacement in [nil, "token-new"] as [String?] {
                let what = "\(status), \(replacement ?? "removed")"
                let (app, keychain) = makeApp(token: "token-old")
                FakeProtocol.reset()
                FakeProtocol.handler = { [self] req in
                    req.value(forHTTPHeaderField: "Authorization") == "Bearer token-new"
                        ? (200, user("u2", plan: "free"))
                        : (status, status == 200 ? user() : Data())
                }
                FakeProtocol.delay = { req in req.value(forHTTPHeaderField: "Authorization") == "Bearer token-old" ? 0.3 : 0 }
                let launch = Task { @MainActor in await app.bootstrap() }
                await waitUntil("the user is asked for") { FakeProtocol.count("GET", "/api/users") == 1 }
                if let replacement { keychain.saveToken(replacement) } else { keychain.deleteToken() }
                await launch.value
                XCTAssertEqual(app.session, replacement == nil ? .signedOut : .signedIn, what)
                XCTAssertEqual(app.store.user?.id, replacement == nil ? nil : "u2", what)
                XCTAssertEqual(keychain.getToken(), replacement, what)
                XCTAssertEqual(FakeProtocol.count("GET", "/api/users"), replacement == nil ? 1 : 2, what)
            }
        }
    }

    // MARK: - Late answers within one session

    /// Every answer has the whole user. One that was read before a change must
    /// not undo it by arriving later.
    func testALateRefreshDoesNotUndoAChange() async throws {
        let before: [String: Any] = ["updatedAt": "2026-01-02T03:04:05.123Z"]
        let after: [String: Any] = [
            "updatedAt": "2026-01-02T03:05:00.123456789Z",
            "firstName": "Alex",
            "folderTree": ["id": "root", "name": "root", "children": [["id": "f1", "name": "Recipes"]]] as [String: Any],
            "userTags": ["soup": 1],
        ]
        let changes: [(what: String, make: @MainActor (Store) async throws -> Void)] = [
            ("folder", { try await $0.createFolder(name: "Recipes") }),
            ("tag", { _ = try await $0.updateLink(id: "l1", UpdateLinkRequest(userTags: ["soup"])) }),
            ("profile", { try await $0.updateUser(UpdateUserRequest(firstName: "Alex")) }),
        ]
        for change in changes {
            let (app, _) = makeApp(token: "token-plus")
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] _ in (200, user(fields: before)) }
            await app.bootstrap()
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] req in
                switch route(req) {
                case "GET /api/users": return (200, user(fields: before))
                case "PATCH /api/links/l1":
                    var body = try! JSONSerialization.jsonObject(with: user(fields: after)) as! [String: Any]
                    body["link"] = ["id": "l1", "url": "https://example.com/l1", "title": "One"]
                    return (200, json(body))
                default: return (200, user(fields: after))
                }
            }
            FakeProtocol.delay = { [self] req in route(req) == "GET /api/users" ? 0.6 : 0 }
            let late = Task { @MainActor in try await app.store.refreshUser() }
            await waitUntil("the refresh is sent") { FakeProtocol.count("GET", "/api/users") == 1 }
            try await change.make(app.store)
            let stale = try await late.value
            XCTAssertEqual(stale.firstName, "Sam", "the refresh was late: \(change.what)")
            XCTAssertEqual(app.store.user?.firstName, "Alex", change.what)
            XCTAssertEqual(app.store.user?.folderTree.children.map(\.name), ["Recipes"], change.what)
            XCTAssertEqual(app.store.user?.userTags, ["soup": 1], change.what)
        }
    }

    /// The same for the answers to two changes.
    func testALateAnswerToAChangeDoesNotUndoANewerOne() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            route(req) == "POST /api/folders"
                ? (200, user(fields: ["updatedAt": "2026-01-02T03:04:05Z"]))
                : (200, user(fields: ["updatedAt": "2026-01-02T03:04:06Z", "firstName": "Alex"]))
        }
        FakeProtocol.delay = { [self] req in route(req) == "POST /api/folders" ? 0.6 : 0 }
        let late = Task { @MainActor in try await app.store.createFolder(name: "Recipes") }
        await waitUntil("the first change is sent") { FakeProtocol.count("POST", "/api/folders") == 1 }
        try await app.store.updateUser(UpdateUserRequest(firstName: "Alex"))
        try await late.value
        XCTAssertEqual(app.store.user?.firstName, "Alex")
    }

    /// The plan can change without a new date. Of two answers that cross, the
    /// one asked for later has the current plan, whichever arrives first.
    func testTheLaterRequestHasTheCurrentPlan() async throws {
        for (folderDelay, refreshDelay) in [(0.3, 0.6), (0.6, 0.3)] {
            let saved: [String: Any] = ["updatedAt": "2026-01-02T03:04:05Z"]
            let (app, _) = await signedInApp()
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] req in (200, user(plan: route(req) == "GET /api/users" ? "free" : "plus", fields: saved)) }
            FakeProtocol.delay = { [self] req in route(req) == "GET /api/users" ? refreshDelay : folderDelay }
            let folder = Task { @MainActor in try await app.store.createFolder(name: "Recipes") }
            await waitUntil("the folder is sent") { FakeProtocol.count("POST /api/folders") == 1 }
            let refresh = Task { @MainActor in try await app.store.refreshUser() }
            try await folder.value
            _ = try await refresh.value
            XCTAssertEqual(app.store.user?.plan, "free", "folder after \(folderDelay) s")
        }
    }

    /// Two servers' clocks can differ, so a newer answer can have the earlier
    /// date. If nothing else was stored since its request was sent, it counts.
    func testAnAnswerThatIsNotLateCountsWhateverItsDate() async throws {
        let requests: [(what: String, send: @MainActor (Store) async throws -> Void)] = [
            ("refresh", { _ = try await $0.refreshUser() }),
            ("profile", { try await $0.updateUser(UpdateUserRequest(firstName: "Alex")) }),
            ("AI answer", { try await $0.setAIConsent(allowed: false) }),
            ("new link", { _ = try await $0.createLink(CreateLinkRequest(url: "https://example.com/l1")) }),
            ("changed link", { _ = try await $0.updateLink(id: "l1", UpdateLinkRequest(title: "One")) }),
            ("deleted link", { try await $0.deleteLink(id: "l1") }),
            ("new folder", { try await $0.createFolder(name: "Recipes") }),
            ("renamed folder", { try await $0.renameFolder(Folder(id: "f1", name: "Soup"), to: "Recipes") }),
            ("moved folder", { try await $0.moveFolder(Folder(id: "f1", name: "Soup"), toParent: "root") }),
            ("deleted folder", { try await $0.deleteFolder(Folder(id: "f1", name: "Soup")) }),
        ]
        for request in requests {
            let (app, _) = makeApp(token: "token-plus")
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] _ in (200, user(answeredAt: "2026-01-02T03:05:00Z", fields: ["updatedAt": "2026-01-02T03:05:00Z"])) }
            await app.bootstrap()
            FakeProtocol.handler = { [self] _ in
                let answer = user(aiAllowed: false, answeredAt: "2026-01-02T03:04:00Z", fields: ["updatedAt": "2026-01-02T03:04:00Z", "firstName": "Alex"])
                var body = try! JSONSerialization.jsonObject(with: answer) as! [String: Any]
                body["link"] = ["id": "l1", "url": "https://example.com/l1", "title": "One"]
                return (200, json(body))
            }
            try await request.send(app.store)
            XCTAssertEqual(app.store.user?.firstName, "Alex", request.what)
            XCTAssertEqual(app.store.access(to: .assistant), .declined, request.what)
            XCTAssertFalse(AIConsentRecord().allowsAI(token: "token-plus"), request.what)
        }
    }

    /// The store was emptied while the request was on its way, even if the
    /// token is still the same.
    func testAnAnswerAfterTheStoreWasClearedIsDropped() async throws {
        let requests: [(route: String, send: @MainActor (Store) async throws -> Void)] = [
            ("GET /api/users", { _ = try await $0.refreshUser() }),
            ("POST /api/folders", { try await $0.createFolder(name: "Recipes") }),
        ]
        for request in requests {
            let (app, _) = await signedInApp()
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] _ in (200, user()) }
            FakeProtocol.delay = { _ in 0.3 }
            let late = Task { @MainActor in try await request.send(app.store) }
            await waitUntil("the request is sent") { FakeProtocol.count(request.route) == 1 }
            app.store.clear()
            try await late.value
            XCTAssertNil(app.store.user, request.route)
        }
    }

    // MARK: - 402 upgrade_required

    /// The server is right about the account and the app was out of date.
    func testA402RefreshesTheUserOnceAndShowsThePrompt() async throws {
        let (app, keychain) = await signedInApp()
        FakeProtocol.reset()
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "POST /api/conversations", "POST /api/conversations/review": return (402, upgradeBody)
            case "GET /api/users": return (200, user(plan: "free"))
            default: return (204, Data())
            }
        }
        // The refresh is slow enough for the second refusal to arrive meanwhile.
        FakeProtocol.delay = { [self] req in route(req) == "GET /api/users" ? 0.6 : 0 }
        // Two refused requests at once share one refresh.
        async let first = app.chat.createConversation()
        async let second: Void = app.chat.startLinkReviewIfDue(pageContext: PageContext(route: "/", query: [:]))
        _ = await (first, second)
        XCTAssertTrue(app.chat.isPlusPromptShown)
        await waitUntil("the user is refreshed") { !app.chat.canAsk }
        await settle()

        assertSignedInAsFree(app, keychain, token: "token-plus")
        XCTAssertTrue(app.chat.isPlusPromptShown)
        XCTAssertTrue(app.toasts.toasts.isEmpty, "the prompt says it; no error on top of it")
        XCTAssertEqual(FakeProtocol.count("GET", "/api/users"), 1, "one refresh")
        XCTAssertEqual(FakeProtocol.count("POST", "/api/conversations"), 1, "no retry")
        XCTAssertEqual(FakeProtocol.count("POST", "/api/conversations/review"), 1, "no retry")
    }

    /// Whatever the refresh says, or if it fails, the session goes on and the
    /// prompt shows.
    func testA402NeverSignsOut() async throws {
        let refreshes: [(String, (Int, Data)?)] = [("no connection", nil), ("still Plus", (200, user(plan: "plus"))), ("server error", (500, Data()))]
        for (name, refresh) in refreshes {
            let (app, keychain) = await signedInApp()
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] req in
                switch route(req) {
                case "POST /api/links/l1/summarize", "POST /api/conversations": return (402, upgradeBody)
                case "GET /api/users": return refresh
                default: return (204, Data())
                }
            }
            await app.store.summarize(linkId: "l1")
            _ = await app.chat.createConversation()
            await waitUntil("the user refresh is tried") { FakeProtocol.count("GET", "/api/users") >= 1 }
            await settle()
            XCTAssertEqual(app.session, .signedIn, name)
            XCTAssertEqual(keychain.getToken(), "token-plus", name)
            XCTAssertNil(app.signedOutReason, name)
            XCTAssertEqual(app.store.refusedSummaries, ["l1"], name)
            XCTAssertTrue(app.chat.isPlusPromptShown, name)
            XCTAssertTrue(app.toasts.toasts.isEmpty, name)
            XCTAssertEqual(FakeProtocol.count("POST", "/api/links/l1/summarize"), 1, name)
        }
    }

    func testARefusedChatMessageGoesBackToTheComposer() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.reset()
        let conversation: [String: Any] = ["id": "c1", "userId": "u1", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": []]
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "GET /api/conversations": return (200, json(["conversations": [conversation]]))
            case "GET /api/conversations/c1": return (200, json(["conversation": conversation]))
            case "PUT /api/conversations/c1/converse": return (402, upgradeBody)
            case "GET /api/users": return (200, user(plan: "free"))
            default: return (204, Data())
            }
        }
        await app.chat.load()
        app.chat.draft = "Tidy my links"
        app.chat.sendDraft(pageContext: PageContext(route: "/", query: [:]))
        XCTAssertEqual(app.chat.draft, "", "on its way")
        await waitUntil("the prompt shows") { app.chat.isPlusPromptShown }
        await settle()
        XCTAssertEqual(app.chat.draft, "Tidy my links")
        XCTAssertTrue(app.chat.messages.isEmpty, "the optimistic message is rolled back")
        XCTAssertFalse(app.chat.isStreaming)
        XCTAssertTrue(app.toasts.toasts.isEmpty)
        XCTAssertEqual(app.session, .signedIn)
        XCTAssertEqual(FakeProtocol.count("PUT", "/api/conversations/c1/converse"), 1, "no retry")
    }

    /// A draft belongs to the account that typed it.
    func testSigningOutClearsTheDraftAndThePrompt() async throws {
        let (app, _) = await signedInApp(plan: "free")
        app.chat.draft = "Tidy my links"
        app.chat.sendDraft(pageContext: PageContext(route: "/", query: [:]))
        XCTAssertTrue(app.chat.isPlusPromptShown)
        app.signOut()
        XCTAssertEqual(app.chat.draft, "")
        XCTAssertFalse(app.chat.isPlusPromptShown)
    }

    func testSigningOutWhileAMessageFailsLeavesNoDraft() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.handler = { _ in (500, Data()) }
        FakeProtocol.delay = { _ in 0.1 }
        app.chat.draft = "Tidy my links"
        app.chat.sendDraft(pageContext: PageContext(route: "/", query: [:]))
        await waitUntil("the message is on its way") { FakeProtocol.count("POST", "/api/conversations") == 1 }
        app.signOut()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.chat.draft, "")
    }

    // MARK: - Links saved outside the app

    /// The list on screen, with its search and filters, is fetched again; the
    /// others wait until they are shown.
    func testReturningToTheForegroundRefreshesTheListOnScreen() async throws {
        let (app, _) = await signedInApp()
        var ids = ["a"]
        FakeProtocol.handler = { [self] req in
            guard route(req) == "GET /api/links" else { return (200, user()) }
            return (200, json(["links": ids.map { ["id": $0, "url": "https://e.com/\($0)", "title": $0] }]))
        }
        let shown = LinkQuery(search: "e", favorite: true)
        await app.store.fetchLinks(LinkQuery())
        await app.store.fetchLinks(shown)
        app.store.activeQuery = shown

        ids = ["b", "a"]
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.links(for: shown)?.map(\.id), ["b", "a"])
        XCTAssertEqual(FakeProtocol.count("GET", "/api/links"), 3)
        let query = FakeProtocol.last("GET", "/api/links")?.url?.query ?? ""
        XCTAssertTrue(query.contains("search=e") && query.contains("favorite=1"), query)
        XCTAssertTrue(app.store.isStale(LinkQuery()))

        // Without a connection, the list stays as it was.
        FakeProtocol.handler = { _ in nil }
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.links(for: shown)?.map(\.id), ["b", "a"])
        XCTAssertEqual(app.session, .signedIn)
    }

    /// The save sheet closes before the server has read the page.
    func testALinkSavedJustBeforeReturningShowsUpByItself() async throws {
        let (app, _) = await signedInApp()
        let ids = Locked(["a"])
        FakeProtocol.handler = { [self] req in
            guard route(req) == "GET /api/links" else { return (200, user()) }
            return (200, json(["links": ids.get().map { ["id": $0, "url": "https://e.com/\($0)", "title": $0] }]))
        }
        await app.store.fetchLinks(LinkQuery())
        app.lateSaveDelays = [.milliseconds(200), .milliseconds(200)]
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.links(for: LinkQuery())?.map(\.id), ["a"])

        ids.set(["b", "a"])
        await eventually("both late refreshes ran", seconds: 15) { FakeProtocol.count("GET", "/api/links") >= 4 }
        await settle()
        XCTAssertEqual(app.store.links(for: LinkQuery())?.map(\.id), ["b", "a"])
        XCTAssertEqual(FakeProtocol.count("GET", "/api/links"), 4)
    }

    func testNothingIsFetchedLateAfterSigningOut() async throws {
        let (app, _) = await signedInApp()
        FakeProtocol.handler = { [self] req in
            route(req) == "GET /api/links" ? (200, json(["links": [[String: Any]]()])) : (200, user())
        }
        await app.store.fetchLinks(LinkQuery())
        app.lateSaveDelays = [.milliseconds(200)]
        await app.refreshOnForeground()
        app.signOut()
        let before = FakeProtocol.count("GET", "/api/links")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(FakeProtocol.count("GET", "/api/links"), before)
    }

    // MARK: - AI consent

    private func openedApp(plan: String = "plus", aiAllowed: Bool?) async -> AppState {
        let (app, _) = makeApp(token: "token-plus")
        FakeProtocol.handler = { [self] _ in (200, user(plan: plan, aiAllowed: aiAllowed)) }
        await app.bootstrap()
        return app
    }

    /// Asked once per launch, only if the account has AI features and hasn't
    /// answered. A free account is asked when it gets Plus.
    func testWhoIsAskedAboutAI() async throws {
        for (plan, answer) in [("free", nil), ("plus", true), ("plus", false)] as [(String, Bool?)] {
            let app = await openedApp(plan: plan, aiAllowed: answer)
            app.offerAIConsent()
            XCTAssertFalse(app.router.isAIConsentOpen, "\(plan) \(String(describing: answer))")
        }

        let app = await openedApp(plan: "free", aiAllowed: nil)
        FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: nil)) }
        await app.refreshOnForeground()
        XCTAssertTrue(app.shouldOfferAIConsent)
        app.offerAIConsent()
        XCTAssertTrue(app.router.isAIConsentOpen)
        // Swiped away: not again until the next launch, and nothing is allowed.
        app.router.isAIConsentOpen = false
        XCTAssertFalse(app.shouldOfferAIConsent)
        XCTAssertFalse(app.chat.canAsk)
    }

    func testTheTourGoesBeforeTheQuestionAboutAI() async {
        let (app, _) = makeApp(token: "token-plus")
        FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: nil, seenTour: false)) }
        await app.bootstrap()
        XCTAssertTrue(app.shouldShowTour)
        app.offerAIConsent()
        XCTAssertFalse(app.router.isAIConsentOpen)

        FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: nil)) }
        await app.markTourCompleted()
        app.offerAIConsent()
        XCTAssertTrue(app.router.isAIConsentOpen)
    }

    func testAnsweringIsSavedAndCanBeChanged() async throws {
        let app = await openedApp(aiAllowed: nil)
        FakeProtocol.reset()
        for answer in [true, false, true] {
            FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: answer)) }
            try await app.store.setAIConsent(allowed: answer)
            XCTAssertEqual(app.chat.canAsk, answer)
        }
        XCTAssertEqual(FakeProtocol.count("PUT", "/api/users/ai-consent"), 3)

        // An answer that wasn't saved doesn't count.
        FakeProtocol.handler = { _ in (500, Data()) }
        try? await app.store.setAIConsent(allowed: false)
        XCTAssertTrue(app.chat.canAsk)
    }

    /// The extensions follow the answer, and a sign-out takes it away.
    func testTheExtensionsFollowTheAnswer() async throws {
        let record = AIConsentRecord()
        let app = await openedApp(aiAllowed: true)
        XCTAssertTrue(record.allowsAI(token: "token-plus"))
        FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: false)) }
        try await app.store.setAIConsent(allowed: false)
        XCTAssertFalse(record.allowsAI(token: "token-plus"))
        FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: true)) }
        try await app.store.setAIConsent(allowed: true)
        XCTAssertTrue(record.allowsAI(token: "token-plus"))

        // Changed on another device: the next refresh brings it.
        for answer in [false, true] {
            FakeProtocol.handler = { [self] _ in (200, user(aiAllowed: answer)) }
            await app.refreshOnForeground()
            XCTAssertEqual(record.allowsAI(token: "token-plus"), answer)
            XCTAssertEqual(app.chat.canAsk, answer)
        }
        app.signOut()
        XCTAssertFalse(record.allowsAI(token: "token-plus"))
    }

    /// A refresh that was already on its way when the answer was saved arrives
    /// after it, with what the server knew before.
    func testALateRefreshDoesNotUndoTheAnswer() async throws {
        for (before, answer) in [(nil, true), (nil, false), (true, false), (false, true)] as [(Bool?, Bool)] {
            let what = "\(String(describing: before)) to \(answer)"
            let record = AIConsentRecord()
            let app = await openedApp(aiAllowed: before)
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] req in
                route(req) == "GET /api/users"
                    ? (200, user(aiAllowed: before))
                    : (200, user(aiAllowed: answer, answeredAt: "2026-01-02T03:05:00Z"))
            }
            FakeProtocol.delay = { [self] req in route(req) == "GET /api/users" ? 0.6 : 0 }
            let late = Task { @MainActor in try await app.store.refreshUser() }
            await waitUntil("the refresh is sent") { FakeProtocol.count("GET", "/api/users") == 1 }
            try await app.store.setAIConsent(allowed: answer)
            let stale = try await late.value
            XCTAssertEqual(stale.aiConsent?.allowed, before, "the refresh was late: \(what)")
            XCTAssertEqual(app.store.user?.aiConsent?.allowed, answer, what)
            XCTAssertEqual(record.allowsAI(token: "token-plus"), answer, what)
        }
    }

    private let declinedBody = Data(#"{"code":"ai_consent_declined","message":"AI is turned off for this account."}"#.utf8)

    /// The two ways an AI request is refused: by the chat and by a link page.
    private var aiRequests: [(route: String, send: @MainActor (AppState) async -> Void)] {
        [("POST /api/conversations", { _ = await $0.chat.createConversation() }),
         ("POST /api/links/l1/summarize", { await $0.store.summarize(linkId: "l1") })]
    }

    /// Turned off elsewhere, and allowed again here before the refusal of an
    /// earlier request arrives.
    func testALateRefusalDoesNotUndoANewerYes() async throws {
        for request in aiRequests {
            let app = await openedApp(aiAllowed: true)
            FakeProtocol.reset()
            FakeProtocol.handler = { [self] req in
                route(req) == request.route ? (403, declinedBody) : (200, user(aiAllowed: true, answeredAt: "2026-01-02T03:05:00Z"))
            }
            FakeProtocol.delay = { [self] req in route(req) == request.route ? 0.6 : 0 }
            let late = Task { @MainActor in await request.send(app) }
            await waitUntil("the request is sent") { FakeProtocol.recorded.contains { route($0) == request.route } }
            try await app.store.setAIConsent(allowed: true)
            await late.value
            await settle()
            XCTAssertEqual(app.store.access(to: .assistant), .allowed, request.route)
        }
    }

    /// A refusal can arrive after someone else has signed in. It is about the
    /// account that asked.
    func testALateRefusalLeavesTheNextAccountAlone() async throws {
        for (status, body) in [(402, upgradeBody), (403, declinedBody)] {
            for request in aiRequests {
                let what = "\(status) \(request.route)"
                let app = await openedApp(aiAllowed: true)
                FakeProtocol.reset()
                FakeProtocol.handler = { [self] req in
                    switch route(req) {
                    case request.route: return (status, body)
                    case "POST /api/users/sessions": return (201, user("u9", token: "token-other"))
                    case "GET /api/users": return (200, user("u9", token: "token-other"))
                    default: return (204, Data())
                    }
                }
                FakeProtocol.delay = { [self] req in route(req) == request.route ? 0.6 : 0 }
                let late = Task { @MainActor in await request.send(app) }
                await waitUntil("the request is sent") { FakeProtocol.recorded.contains { route($0) == request.route } }
                app.signOut()
                try await app.signIn(email: "other@example.com", password: "secret1")
                await late.value
                await settle()
                XCTAssertEqual(app.store.user?.id, "u9", what)
                XCTAssertEqual(app.store.access(to: .assistant), .allowed, what)
                XCTAssertEqual(FakeProtocol.count("GET", "/api/users"), 0, "nothing to refresh: \(what)")
            }
        }
    }

    /// AI was turned off on another client: the message comes back, and the
    /// chat says why instead of showing an error.
    func testAChatMessageRefusedForWantOfConsentGoesBackToTheComposer() async throws {
        let app = await openedApp(aiAllowed: true)
        let conversation: [String: Any] = ["id": "c1", "userId": "u1", "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z", "length": 0, "messages": [[String: Any]]()]
        FakeProtocol.handler = { [self] req in
            switch route(req) {
            case "GET /api/conversations": return (200, json(["conversations": [conversation]]))
            case "GET /api/conversations/c1": return (200, json(["conversation": conversation]))
            case "PUT /api/conversations/c1/converse": return (403, json(["code": "ai_consent_declined", "message": "AI is turned off for this account."]))
            default: return (204, Data())
            }
        }
        await app.chat.load()
        app.chat.draft = "Tidy my links"
        app.chat.sendDraft(pageContext: PageContext(route: "/", query: [:]))
        await waitUntil("AI counts as turned off") { app.chat.access == .declined }
        await waitUntil("the message is back") { app.chat.draft == "Tidy my links" }
        XCTAssertTrue(app.chat.messages.isEmpty)
        XCTAssertFalse(app.chat.isPlusPromptShown)
        XCTAssertTrue(app.toasts.toasts.isEmpty)
        XCTAssertEqual(app.session, .signedIn)
    }
}
