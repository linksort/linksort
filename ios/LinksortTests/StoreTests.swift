import XCTest
import LinksortKit
@testable import Linksort

/// Exercises the react-query-like cache behaviour of `Store` against a fake server.
@MainActor
final class StoreTests: XCTestCase {
    private final class FakeProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
        /// Seconds before the next list is answered, as it was when asked for.
        static let listDelay = Locked<TimeInterval>(0)
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let (status, body) = FakeProtocol.handler?(request) ?? (500, Data())
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            let deliver: @Sendable () -> Void = { [self] in
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }
            let isList = request.httpMethod == "GET" && request.url!.path == "/api/links"
            let delay = isList ? FakeProtocol.listDelay.withValue { value -> TimeInterval in
                defer { value = 0 }
                return value
            } : 0
            if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: deliver) } else { deliver() }
        }
        override func stopLoading() {}
    }

    private func makeStore() -> Store {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProtocol.self]
        let api = APIClient(baseURL: URL(string: "https://linksort.test")!, session: URLSession(configuration: config), tokenProvider: InMemoryKeychain(token: "t"))
        return Store(api: api, toasts: ToastCenter())
    }

    nonisolated private func json(_ obj: Any) -> Data { try! JSONSerialization.data(withJSONObject: obj) }

    nonisolated private func linkJSON(_ id: String, title: String = "T", favorite: Bool = false) -> [String: Any] {
        ["id": id, "url": "https://e.com/\(id)", "title": title, "isFavorite": favorite, "createdAt": "2024-09-04T18:21:07Z", "updatedAt": "2024-09-04T18:21:07Z"]
    }

    private let userJSON: [String: Any] = ["id": "u1", "email": "a@b.c", "firstName": "A", "token": "t", "folderTree": ["id": "root", "name": "root", "children": [["id": "f1", "name": "Reads", "children": []]]], "tagTree": ["name": "root", "path": "root", "children": []], "userTags": [:]]

    func testFetchCachesPerQueryAndCreatePrepends() async throws {
        let store = makeStore()
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/links"):
                let favorite = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "favorite" }!.value == "1"
                return (200, json(["links": favorite ? [linkJSON("fav")] : [linkJSON("a"), linkJSON("b")]]))
            case ("POST", "/api/links"):
                return (201, json(["link": linkJSON("new"), "user": userJSON]))
            default:
                return (404, json(["message": "nope"]))
            }
        }
        let all = LinkQuery()
        let favs = LinkQuery(favorite: true)
        await store.fetchLinks(all)
        await store.fetchLinks(favs)
        XCTAssertEqual(store.links(for: all)?.map(\.id), ["a", "b"])
        XCTAssertEqual(store.links(for: favs)?.map(\.id), ["fav"])
        XCTAssertEqual(store.status(for: all), .loaded)

        store.activeQuery = all
        let created = try await store.createLink(CreateLinkRequest(url: "https://e.com/new"))
        XCTAssertEqual(created.id, "new")
        XCTAssertEqual(store.links(for: all)?.map(\.id), ["new", "a", "b"])
        XCTAssertEqual(store.user?.folderTree.children.first?.name, "Reads", "user replaced from mutation response")
        XCTAssertTrue(store.isStale(favs), "other lists are invalidated")
        XCTAssertFalse(store.isStale(all))

        // A list fetched before the answer to a save arrived has the link.
        _ = try await store.createLink(CreateLinkRequest(url: "https://e.com/new"))
        XCTAssertEqual(store.links(for: all)?.map(\.id), ["new", "a", "b"])
    }

    func testOnlyAFullPageMayHaveANextOne() async throws {
        let store = makeStore()
        var count = LinkQuery.defaultPageSize
        FakeProtocol.handler = { [self] req in
            req.httpMethod == "DELETE"
                ? (200, json(["user": userJSON]))
                : (200, json(["links": (0..<count).map { linkJSON("l\($0)") }]))
        }
        let q = LinkQuery()
        XCTAssertFalse(store.mayHaveNextPage(q))
        await store.fetchLinks(q)
        XCTAssertTrue(store.mayHaveNextPage(q))

        try await store.deleteLink(id: "l0")
        XCTAssertEqual(store.links(for: q)?.count, count - 1)
        XCTAssertTrue(store.mayHaveNextPage(q), "the page was full")

        count -= 1
        await store.fetchLinks(q, force: true)
        XCTAssertFalse(store.mayHaveNextPage(q))
    }

    func testUpdateReplacesInListsAndDetail() async throws {
        let store = makeStore()
        FakeProtocol.handler = { [self] req in
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/links"): return (200, json(["links": [linkJSON("a"), linkJSON("b")]]))
            case ("GET", "/api/links/a"): return (200, json(["link": linkJSON("a")]))
            case ("PATCH", "/api/links/a"): return (200, json(["link": linkJSON("a", title: "Updated", favorite: true), "user": userJSON]))
            case ("DELETE", "/api/links/b"): return (200, json(["user": userJSON]))
            default: return (404, json(["message": "nope"]))
            }
        }
        let q = LinkQuery()
        await store.fetchLinks(q)
        await store.fetchLink(id: "a")
        let link = store.link(id: "a")!
        await store.toggleFavorite(link)
        XCTAssertEqual(store.link(id: "a")?.title, "Updated")
        XCTAssertEqual(store.links(for: q)?.first?.isFavorite, true)
        XCTAssertEqual(store.toasts.toasts.last?.title, "Link added to favorites")

        try await store.deleteLink(id: "b")
        XCTAssertEqual(store.links(for: q)?.map(\.id), ["a"])
        XCTAssertEqual(store.toasts.toasts.last?.title, "Link deleted")
    }

    /// `useHighlights`: every endpoint returns the whole link, which replaces the
    /// detail cache and is patched into cached lists; annotated lists the link
    /// isn't in yet go stale.
    func testHighlightMutationsReplaceDetailAndPatchLists() async throws {
        let store = makeStore()
        var highlights: [[String: Any]] = []
        FakeProtocol.handler = { [self] req in
            func link() -> [String: Any] {
                var l = linkJSON("a")
                l["highlights"] = highlights
                l["isAnnotated"] = !highlights.isEmpty
                return l
            }
            switch (req.httpMethod, req.url!.path) {
            case ("GET", "/api/links"):
                let annotated = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "annotated" }!.value == "1"
                return (200, json(["links": annotated ? [] : [linkJSON("a"), linkJSON("b")]]))
            case ("GET", "/api/links/a"): return (200, json(["link": link()]))
            case ("POST", "/api/links/a/highlights"):
                highlights.append(["id": "h1", "exact": "quoted", "note": ""])
                return (201, json(["link": link()]))
            case ("PATCH", "/api/links/a/highlights/h1"):
                highlights[0]["note"] = "my note"
                return (200, json(["link": link()]))
            case ("DELETE", "/api/links/a/highlights/h1"):
                highlights = []
                return (200, json(["link": link()]))
            default: return (404, json(["message": "nope"]))
            }
        }
        let all = LinkQuery()
        let annotated = LinkQuery(annotated: true)
        await store.fetchLinks(all)
        await store.fetchLinks(annotated)
        await store.fetchLink(id: "a")

        let created = try await store.createHighlight(linkId: "a", quote: HighlightQuote(exact: "quoted", prefix: "p", suffix: "s", start: 1, end: 7))
        XCTAssertEqual(created?.id, "h1")
        XCTAssertEqual(store.link(id: "a")?.highlights.map(\.id), ["h1"])
        XCTAssertEqual(store.links(for: all)?.first?.highlights.count, 1, "patched into the cached list")
        XCTAssertTrue(store.isStale(annotated), "the Notes & highlights list must refetch")
        XCTAssertFalse(store.isStale(all))

        try await store.updateHighlightNote(linkId: "a", highlightId: "h1", note: "my note")
        XCTAssertEqual(store.link(id: "a")?.highlights.first?.note, "my note")

        try await store.removeHighlight(linkId: "a", highlightId: "h1")
        XCTAssertEqual(store.link(id: "a")?.highlights, [])
        XCTAssertEqual(store.links(for: all)?.first?.highlights, [])
        XCTAssertTrue(store.toasts.toasts.isEmpty, "highlight mutations are silent on success")
    }

    func testHighlightErrorIsToastedAndRethrown() async {
        let store = makeStore()
        FakeProtocol.handler = { _ in (400, Data("{\"exact\":\"Select some text to highlight.\"}".utf8)) }
        do {
            _ = try await store.createHighlight(linkId: "a", quote: HighlightQuote(exact: ""))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(store.toasts.toasts.last?.title, "Select some text to highlight.")
        }
    }

    /// Home fetches whenever it is shown, so an answer can be older than what
    /// was just done here.
    func testAnOlderListDoesNotBringBackADeletedLink() async throws {
        let store = makeStore()
        let q = LinkQuery()
        let served = Locked(["a", "b"])
        let lists = Locked(0)
        FakeProtocol.handler = { [self] req in
            if req.httpMethod == "DELETE" {
                served.set(["a"])
                return (200, json(["user": userJSON]))
            }
            lists.withValue { $0 += 1 }
            return (200, json(["links": served.get().map { linkJSON($0) }]))
        }
        await store.fetchLinks(q)
        XCTAssertEqual(store.links(for: q)?.map(\.id), ["a", "b"])

        FakeProtocol.listDelay.set(0.5)
        let refresh = Task { @MainActor in await store.fetchLinks(q, force: true) }
        while lists.get() < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await store.deleteLink(id: "b")
        XCTAssertEqual(store.links(for: q)?.map(\.id), ["a"])
        await refresh.value
        XCTAssertEqual(store.links(for: q)?.map(\.id), ["a"])
        XCTAssertEqual(lists.get(), 3)
    }

    func testProfileFieldsFollowTheAccountUnlessEdited() {
        func fields(_ first: String, _ last: String, _ email: String) -> ProfileFields {
            var f = ProfileFields()
            (f.firstName, f.lastName, f.email) = (first, last, email)
            return f
        }
        var shown = ProfileFields()
        let saved = fields("Sam", "Lee", "s@e.com")
        shown.update(from: ProfileFields(), to: saved)
        XCTAssertEqual(shown, saved)
        shown.lastName = "Le"
        shown.update(from: saved, to: fields("Samuel", "Lea", "new@e.com"))
        XCTAssertEqual(shown, fields("Samuel", "Le", "new@e.com"))
    }

    func testFailedFetchRecordsError() async {
        let store = makeStore()
        FakeProtocol.handler = { _ in (500, Data("{\"message\":\"Something has gone wrong\"}".utf8)) }
        let q = LinkQuery()
        await store.fetchLinks(q)
        XCTAssertEqual(store.status(for: q).error?.status, 500)
        XCTAssertNil(store.links(for: q))
    }

    func testFolderMutationsUpdateUserAndToast() async throws {
        let store = makeStore()
        FakeProtocol.handler = { [self] req in
            if req.httpMethod == "POST", req.url!.path == "/api/folders" { return (201, json(["user": userJSON])) }
            if req.httpMethod == "PATCH" { return (200, json(["user": userJSON])) }
            if req.httpMethod == "DELETE" { return (200, json(["user": userJSON])) }
            return (404, Data())
        }
        try await store.createFolder(name: "Reads")
        XCTAssertEqual(store.toasts.toasts.last?.title, "Folder \"Reads\" created")
        let folder = store.folderTree.children[0]
        try await store.renameFolder(folder, to: "Essays")
        XCTAssertEqual(store.toasts.toasts.last?.title, "Folder \"Essays\" renamed")
        try await store.moveFolder(folder, toParent: Folder.rootID)
        XCTAssertEqual(store.toasts.toasts.last?.title, "Moved folder")
        try await store.deleteFolder(folder)
        XCTAssertEqual(store.toasts.toasts.last?.title, "Folder \"Reads\" deleted")
    }

    func testNoSummaryIsRequestedWithoutTheFeature() async {
        let store = makeStore()
        store.user = User(id: "u1", email: "a@b.c", firstName: "A", token: "t", plan: "free", features: .none)
        var summarizeRequests = 0
        FakeProtocol.handler = { [self] req in
            if req.url!.path.hasSuffix("/summarize") { summarizeRequests += 1 }
            return (200, json(["link": linkJSON("a")]))
        }
        await store.fetchLink(id: "a")
        await store.summarize(linkId: "a")
        XCTAssertEqual(summarizeRequests, 0)
        XCTAssertEqual(store.link(id: "a")?.isSummarized, false)
        XCTAssertTrue(store.toasts.toasts.isEmpty)
    }

    /// The link still counts as missing its summary, so the page can say so.
    func testARefusedSummaryIsRememberedWithoutAnError() async {
        let store = makeStore()
        store.user = account(AIConsent(allowed: true))
        FakeProtocol.handler = { [self] req in
            req.url!.path.hasSuffix("/summarize")
                ? (402, json(["code": "upgrade_required", "feature": "summaries", "message": "Upgrade"]))
                : (200, json(["link": linkJSON("a")]))
        }
        await store.fetchLink(id: "a")
        await store.summarize(linkId: "a")
        XCTAssertEqual(store.refusedSummaries, ["a"])
        XCTAssertEqual(store.link(id: "a")?.isSummarized, false)
        XCTAssertTrue(store.toasts.toasts.isEmpty)
        store.clear()
        XCTAssertTrue(store.refusedSummaries.isEmpty)
    }

    /// The Plus texts say what is included and nothing about getting it.
    func testPlusTextsSayNothingAboutBuying() {
        for feature in UserFeature.allCases {
            let text = "\(feature.plusTitle) \(feature.plusDescription)"
            XCTAssertTrue(text.contains("Linksort Plus includes"))
            for word in ["upgrade", "subscri", "buy", "purchase", "price", "$", "linksort.com", "website", "!", "\u{2014}"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(text): \(word)")
            }
        }
    }

    // MARK: - AI consent

    private func account(_ consent: AIConsent?) -> User {
        User(id: "u1", email: "a@b.c", firstName: "A", token: "t", aiConsent: consent)
    }

    func testNoSummaryIsRequestedBeforeAIIsAllowed() async {
        let store = makeStore()
        var summarizeRequests = 0
        FakeProtocol.handler = { [self] req in
            if req.url!.path.hasSuffix("/summarize") { summarizeRequests += 1 }
            return (200, json(["link": linkJSON("a")]))
        }
        await store.fetchLink(id: "a")
        for consent in [nil, AIConsent(allowed: false)] {
            store.user = account(consent)
            await store.summarize(linkId: "a")
        }
        XCTAssertEqual(summarizeRequests, 0)
        XCTAssertEqual(store.link(id: "a")?.isSummarized, false, "the page can still say why")
        store.user = account(AIConsent(allowed: true))
        await store.summarize(linkId: "a")
        XCTAssertEqual(summarizeRequests, 1)
    }

    /// Turned off on another client: no error, and the page shows the prompt.
    func testASummaryRefusedForWantOfConsentTurnsAIOff() async {
        let store = makeStore()
        store.user = account(AIConsent(allowed: true))
        FakeProtocol.handler = { [self] req in
            req.url!.path.hasSuffix("/summarize")
                ? (403, json(["code": "ai_consent_declined", "message": "AI is turned off for this account."]))
                : (200, json(["link": linkJSON("a")]))
        }
        await store.fetchLink(id: "a")
        await store.summarize(linkId: "a")
        XCTAssertEqual(store.access(to: .summaries), .declined)
        XCTAssertEqual(store.link(id: "a")?.isSummarized, false)
        XCTAssertTrue(store.toasts.toasts.isEmpty)
    }

    /// The 403 has no date. It still beats the answer it contradicts, and
    /// gives way to a real one.
    func testARefusalHoldsUntilANewerAnswer() {
        let store = makeStore()
        let answered = Date(timeIntervalSince1970: 1_700_000_000)
        store.user = account(AIConsent(allowed: true, answeredAt: answered))
        store.noteAIDeclined(after: store.user?.aiConsent)
        store.user = account(AIConsent(allowed: true, answeredAt: answered))
        XCTAssertEqual(store.access(to: .assistant), .declined, "a late response")
        store.user = account(AIConsent(allowed: true, answeredAt: answered.addingTimeInterval(1)))
        XCTAssertEqual(store.access(to: .assistant), .allowed, "turned on again elsewhere")
        store.clear()
        XCTAssertNil(store.user)
    }

    /// Auto tags are made on the server at save, so the save itself has to say no.
    func testASaveAsksForNoAIUntilItIsAllowed() async throws {
        let store = makeStore()
        var bodies: [[String: Any]] = []
        FakeProtocol.handler = { [self] req in
            var data = Data()
            if let stream = req.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[0..<n]) }
                stream.close()
            }
            bodies.append((try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
            return (201, json(["link": linkJSON("new")]))
        }
        for consent in [nil, AIConsent(allowed: false), AIConsent(allowed: true)] {
            store.user = account(consent)
            _ = try await store.createLink(CreateLinkRequest(url: "https://e.com/new"))
        }
        XCTAssertEqual(bodies.map { $0["url"] as? String }, Array(repeating: "https://e.com/new", count: 3))
        XCTAssertEqual(bodies.map { $0["noAI"] as? Bool }, [true, true, nil])
    }
}
