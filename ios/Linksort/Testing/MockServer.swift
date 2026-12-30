import UIKit
import LinksortKit

/// A tiny in-process fake of the Linksort API used when the app is launched with
/// `-UITestMock` (see `LinksortUITests`). It serves canned JSON through a
/// `URLProtocol`, so the whole UI can be exercised without network access.
///
/// Mock data: links `l1` ("Mock First Link", favorite, with an article, a note
/// and one highlight — so it shows up in Notes & highlights) and `l2` (in
/// folder "Long Reads"). Highlight endpoints mutate the in-memory list.
///
/// Plans: the mock account has Linksort Plus. `free@example.com` signs in as
/// an account on the free plan, and so does the web sign-in token
/// `mock-free-token`. A free account has one old chat, is refused the AI
/// endpoints, and finds that `l2` could have a summary. See `-MockFreePlan`,
/// `-MockLosesPlus`, `-MockRegainsPlus` and `-MockUpgradeRequired` below.
///
/// App Store purchases are off, as they are in production, unless
/// `-MockAppStore` is passed (see also `FakeAppStore`).
final class MockServer: URLProtocol {
    nonisolated(unsafe) private static var signedIn = false
    /// `-MockFreePlan`: the stored session's account is on the free plan
    /// (with `-MockSignedIn`: a token saved while the account still had Plus).
    private static let isFreePlan = ProcessInfo.processInfo.arguments.contains("-MockFreePlan")
    /// `-MockLosesPlus`: the account has Plus at launch and is on the free
    /// plan from the moment the app goes to the background, or an AI request
    /// is refused (`-MockUpgradeRequired`).
    private static let losesPlus = ProcessInfo.processInfo.arguments.contains("-MockLosesPlus")
    nonisolated(unsafe) private static var hasLostPlus = false
    /// `-MockRegainsPlus`: from the moment the app goes to the background, the
    /// account has Plus and nothing is refused.
    private static let regainsPlus = ProcessInfo.processInfo.arguments.contains("-MockRegainsPlus")
    /// `-MockSavesInBackground`: a link is saved elsewhere (`l3`, "Mock Shared
    /// Link") when the app goes to the background.
    private static let savesInBackground = ProcessInfo.processInfo.arguments.contains("-MockSavesInBackground")
    /// `-MockNoAutoTags`: the account never had auto tags. `-MockUnsorted`: its
    /// links have no folders or personal tags either.
    private static let isUnsorted = ProcessInfo.processInfo.arguments.contains("-MockUnsorted")
    private static let hasNoAutoTags = isUnsorted || ProcessInfo.processInfo.arguments.contains("-MockNoAutoTags")
    /// `-MockChatFails`: `converse` answers 500.
    private static let chatFails = ProcessInfo.processInfo.arguments.contains("-MockChatFails")
    /// Made with the sign-up form: free, without links, and due for the tour.
    nonisolated(unsafe) private static var isNewAccount = false
    /// The mock account has allowed AI. `-MockAIUnanswered`: it hasn't
    /// answered; an AI request before "Allow" is answered 500, which the
    /// tests would see. `-MockAIDeclined`: it has said no.
    /// `-MockAIDeclinedElsewhere`: it says no on another client after launch,
    /// so AI requests are refused with 403.
    nonisolated(unsafe) private static var aiAllowed: Bool? = {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-MockAIUnanswered") { return nil }
        return !args.contains("-MockAIDeclined")
    }()
    /// Every answer is later than the one before, as on the server.
    nonisolated(unsafe) private static var aiAnsweredAt = Date(timeIntervalSince1970: 1_725_474_067)
    private static func answerAI(_ allowed: Bool) {
        aiAllowed = allowed
        aiAnsweredAt += 60
    }
    nonisolated(unsafe) private static var declinesElsewhere = ProcessInfo.processInfo.arguments.contains("-MockAIDeclinedElsewhere")
    nonisolated(unsafe) private static var backgroundObserver: NSObjectProtocol?
    /// `-MockUpgradeRequired`: the AI endpoints (conversations, converse,
    /// review, summarize) answer `402 upgrade_required`.
    nonisolated(unsafe) private static var refusesAI = ProcessInfo.processInfo.arguments.contains("-MockUpgradeRequired")
    /// `-MockAppStore`: purchases can be started, and a transaction sent to
    /// the server gives the account Plus.
    static let sellsPlus = ProcessInfo.processInfo.arguments.contains("-MockAppStore")
    /// `-MockConfirmFails`: the server answers a transaction with 500 until
    /// the app has been in the background. `-MockConfirmRefused`: with 409.
    nonisolated(unsafe) private static var confirmFails = ProcessInfo.processInfo.arguments.contains("-MockConfirmFails")
    private static let confirmRefused = ProcessInfo.processInfo.arguments.contains("-MockConfirmRefused")
    /// `-MockPlanElsewhere`: the free account got Plus on another device after
    /// launch, so starting a purchase is answered with 409.
    private static let hasPlanElsewhere = ProcessInfo.processInfo.arguments.contains("-MockPlanElsewhere")
    nonisolated(unsafe) private static var hasBoughtPlus = false
    /// `-MockBilling '<json>'`: replaces `user.billing`.
    nonisolated(unsafe) private static let billing: [String: Any]? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-MockBilling"), i + 1 < args.count else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(args[i + 1].utf8)) as? [String: Any]
    }()
    /// `-MockBilling` with `trialEndsAt`: the account has Plus and can buy it.
    private static var isOnTrial: Bool { billing?["trialEndsAt"] != nil }
    static let productID = "com.linksort.plus.yearly"
    static let freeEmail = "free@example.com"
    static let freeToken = "mock-free-token"
    /// `-MockLinkReview`: `POST /api/conversations/review` returns 201 once and
    /// the review turn streams a reply ending in a choices block.
    nonisolated(unsafe) private static var pendingLinkReview = ProcessInfo.processInfo.arguments.contains("-MockLinkReview")
    /// `-MockCoverImages` swaps in the cover fixture (`MockCoverImages.swift`).
    nonisolated(unsafe) private static var links: [[String: Any]] = (isCoverImageFixture ? coverImageLinks : initialLinks).map(untagged)
    private static let lock = NSLock()

    static func makeSession() -> URLSession {
        if backgroundObserver == nil {
            backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                lock.lock(); defer { lock.unlock() }
                hasLostPlus = losesPlus && !regainsPlus
                if regainsPlus { refusesAI = false }
                confirmFails = false
                if savesInBackground {
                    links.insert(initialLinks[1].merging(["id": "l3", "url": "https://example.com/shared", "title": "Mock Shared Link", "folderId": "root", "tagPaths": [String](), "tagDetails": [String]()]) { $1 }, at: 0)
                }
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// Signing in or up with these: no connection, and no answer at all.
    private static let offlineEmail = "offline@example.com"
    private static let silentEmail = "silent@example.com"

    override func startLoading() {
        let request = MockServer.materializingBody(self.request)
        if request.httpMethod == "POST", let sent = request.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["email"] as? String {
            if sent == MockServer.silentEmail { return }
            if sent == MockServer.offlineEmail {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
        }
        let (status, body) = MockServer.respond(to: request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands URLProtocol a body *stream* for POST/PATCH; read it into `httpBody`.
    private static func materializingBody(_ request: URLRequest) -> URLRequest {
        guard request.httpBody == nil, let stream = request.httpBodyStream else { return request }
        var req = request
        stream.open()
        defer { stream.close() }
        var data = Data()
        let size = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let n = stream.read(buffer, maxLength: size)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        req.httpBody = data
        return req
    }

    // MARK: - Routing

    private static func respond(to request: URLRequest) -> (Int, Data) {
        lock.lock(); defer { lock.unlock() }
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let bearer = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        let free = (isFreePlan || hasLostPlus || bearer == freeToken) && !hasBoughtPlus
        let user = user(free: free)
        if refusesAI || free, isAIRoute(method: method, path: path) {
            if losesPlus { hasLostPlus = true }
            return (402, json(["code": "upgrade_required", "feature": path.hasSuffix("/summarize") ? "summaries" : "assistant", "message": "Upgrade to Linksort Plus to use the AI assistant."]))
        }
        if isAIRoute(method: method, path: path) {
            if declinesElsewhere {
                declinesElsewhere = false
                answerAI(false)
            }
            if aiAllowed == false { return (403, json(["code": "ai_consent_declined", "message": "AI is turned off for this account."])) }
            if aiAllowed == nil { return (500, json(["message": "AI request before consent"])) }
        }
        if chatFails, path.hasSuffix("/converse") { return (500, json(["message": "Something went wrong."])) }
        switch (method, path) {
        case ("POST", "/api/users/sessions"):
            if body?["password"] as? String == "wrongpass" {
                return (400, json(["message": "Invalid credentials given."]))
            }
            signedIn = true
            return (201, json(["user": self.user(free: isFreePlan || body?["email"] as? String == freeEmail)]))
        case ("GET", "/sign-up"):
            return (200, Data(#"<meta name="csrf" content="mock-csrf" />"#.utf8))
        case ("POST", "/api/users"):
            var errors: [String: String] = [:]
            if (body?["firstName"] as? String ?? "").isEmpty { errors["firstName"] = "This field is required." }
            if (body?["password"] as? String ?? "").count < 6 { errors["password"] = "This field must be at least 6 characters long." }
            if errors.isEmpty, body?["email"] as? String == "taken@example.com" { errors["email"] = "This email has already been registered." }
            guard errors.isEmpty else { return (400, json(errors)) }
            signedIn = true
            isNewAccount = true
            links = []
            return (201, json(["user": self.user(free: true)]))
        case ("DELETE", "/api/users/sessions"):
            signedIn = false
            return (204, Data())
        case ("DELETE", "/api/users"):
            signedIn = false
            return (204, Data())
        case ("GET", "/api/users"):
            return (200, json(["user": user]))
        case ("PATCH", "/api/users"):
            if body?["hasSeenWelcomeTour"] as? Bool == true { isNewAccount = false }
            return (200, json(["user": self.user(free: free)]))
        case ("PUT", "/api/users/ai-consent"):
            guard let allowed = body?["allowed"] as? Bool else { return (400, json(["message": "Invalid."])) }
            answerAI(allowed)
            return (200, json(["user": self.user(free: free)]))
        case ("POST", "/api/billing/apple/start") where sellsPlus:
            if hasPlanElsewhere { hasBoughtPlus = true }
            guard free || isOnTrial, !hasPlanElsewhere else { return (409, json(["message": "You already have a subscription. You subscribed in the App Store."])) }
            return (200, json(["productId": productID, "appAccountToken": "6f1f7c1e-6f0f-4d0e-9a55-0d6f3f1f2a10"]))
        case ("POST", "/api/billing/apple/transactions") where sellsPlus:
            if confirmFails { return (500, json(["message": "Something went wrong."])) }
            if confirmRefused { return (409, json(["message": "This subscription belongs to another Linksort account. Sign in to that account to use it."])) }
            hasBoughtPlus = true
            return (204, Data())
        case ("GET", "/api/links"):
            let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            var result = links.map(listProjection)
            if q["favorite"] == "1" { result = result.filter { $0["isFavorite"] as? Bool == true } }
            if q["annotated"] == "1" { result = result.filter { $0["isAnnotated"] as? Bool == true } }
            if let f = q["folder"], f != "root", !f.isEmpty { result = result.filter { $0["folderId"] as? String == f } }
            if let t = q["tag"], !t.isEmpty { result = result.filter { ($0["tagPaths"] as? [String])?.contains(t) == true } }
            if let u = q["usertag"], !u.isEmpty { result = result.filter { ($0["userTags"] as? [String])?.contains(u) == true } }
            if let s = q["search"], !s.isEmpty { result = result.filter { ($0["title"] as? String)?.localizedCaseInsensitiveContains(s) == true } }
            if let p = q["page"], let n = Int(p), n > 0 { result = [] }
            return (200, json(["links": result]))
        case ("POST", "/api/links"):
            return (201, json(["link": links[0], "user": user]))
        case ("GET", "/api/conversations"):
            return (200, json(["conversations": free ? [oldChat] : []]))
        case ("GET", "/api/conversations/old"):
            return (200, json(["conversation": oldChat]))
        case ("POST", "/api/conversations/review"):
            guard pendingLinkReview else { return (204, Data()) }
            pendingLinkReview = false
            return (201, json(["conversation": ["id": "rev", "kind": "link_review", "userId": "u1", "createdAt": now, "updatedAt": now, "length": 0, "messages": []], "newLinkCount": 3]))
        case ("GET", "/api/conversations/rev"):
            return (200, json(["conversation": ["id": "rev", "kind": "link_review", "userId": "u1", "createdAt": now, "updatedAt": now, "length": 0, "messages": []]]))
        case ("PUT", "/api/conversations/rev/converse"):
            if body?["trigger"] as? String == "link_review" {
                let stream = """
                {"textDelta":"Welcome back! Since your last visit you saved **3 links**, all about couches and living-room furniture.\\n\\nWant me to create a \\"Couch Options\\" folder and move those links into it?\\n\\n```choices\\nYes, do it\\nNo thanks\\nShow me the links first\\n```"}

                """
                return (200, Data(stream.utf8))
            }
            let stream = """
            {"textDelta":"Got it."}
            {"toolUseDelta":{"id":"t2","name":"create_folder","type":"request"}}
            {"toolUseDelta":{"id":"t2","name":"create_folder","type":"response","status":"success"}}
            {"textDelta":"Created **Couch Options** and moved the links. Anything else?"}

            """
            return (200, Data(stream.utf8))
        case ("POST", "/api/conversations"):
            return (201, json(["conversation": ["id": "c1", "userId": "u1", "createdAt": now, "updatedAt": now, "length": 0, "messages": []]]))
        case ("GET", "/api/conversations/c1"):
            return (200, json(["conversation": ["id": "c1", "userId": "u1", "createdAt": now, "updatedAt": now, "length": 0, "messages": []]]))
        case ("PUT", "/api/conversations/c1/converse"):
            let stream = """
            {"textDelta":"Sure — let me look at your links."}
            {"toolUseDelta":{"id":"t1","name":"get_links","type":"request"}}
            {"toolUseDelta":{"id":"t1","name":"get_links","type":"response","status":"success"}}
            {"textDelta":"You have **2 links**:\\n\\n- Mock First Link\\n- Mock Second Link"}

            """
            return (200, Data(stream.utf8))
        default:
            return respondToLinkRoutes(method: method, path: path, body: body, user: user)
        }
    }

    /// `/api/links/{id}[/summarize|/highlights[/{hid}]]`.
    private static func respondToLinkRoutes(method: String, path: String, body: [String: Any]?, user: [String: Any]) -> (Int, Data) {
        guard path.hasPrefix("/api/links/") else { return (404, json(["message": "Not found"])) }
        let parts = path.dropFirst("/api/links/".count).split(separator: "/").map(String.init)
        guard let id = parts.first, let idx = links.firstIndex(where: { $0["id"] as? String == id }) else {
            return (404, json(["message": "Not found"]))
        }
        switch (method, parts.count, parts.dropFirst().first) {
        case ("GET", 1, _):
            var link = links[idx]
            // The server's `isSummarized` is false while a summary could still be made.
            if refusesAI || aiAllowed != true || declinesElsewhere || (user["plan"] as? String) == "free" { link["isSummarized"] = link["summary"] as? String != "" }
            return (200, json(["link": link]))
        case ("PATCH", 1, _):
            if let annotation = body?["annotation"] as? String { links[idx]["annotation"] = annotation }
            if let tags = body?["userTags"] as? [String] { links[idx]["userTags"] = tags }
            if let fav = body?["isFavorite"] as? Bool { links[idx]["isFavorite"] = fav }
            if let folder = body?["folderId"] as? String { links[idx]["folderId"] = folder }
            recomputeAnnotated(idx)
            return (200, json(["link": links[idx], "user": user]))
        case ("DELETE", 1, _):
            links.remove(at: idx)
            return (200, json(["user": user]))
        case ("POST", 2, "summarize"):
            links[idx].merge(["summary": "<p>A fresh summary.</p>", "isSummarized": true]) { $1 }
            return (200, json(["link": links[idx]]))
        case ("POST", 2, "highlights"):
            guard let exact = (body?["exact"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !exact.isEmpty else {
                return (400, json(["exact": "Select some text to highlight."]))
            }
            var hs = links[idx]["highlights"] as? [[String: Any]] ?? []
            hs.append([
                "id": "h\(hs.count + 1)-\(Int(Date().timeIntervalSince1970))", "exact": exact,
                "prefix": body?["prefix"] as? String ?? "", "suffix": body?["suffix"] as? String ?? "",
                "start": body?["start"] as? Int ?? 0, "end": body?["end"] as? Int ?? 0,
                "note": body?["note"] as? String ?? "", "createdAt": now, "updatedAt": now,
            ])
            links[idx]["highlights"] = hs
            recomputeAnnotated(idx)
            return (201, json(["link": links[idx]]))
        case ("PATCH", 3, "highlights"):
            var hs = links[idx]["highlights"] as? [[String: Any]] ?? []
            guard let h = hs.firstIndex(where: { $0["id"] as? String == parts[2] }) else { return (404, json(["message": "highlight not found"])) }
            if let note = body?["note"] as? String { hs[h]["note"] = note }
            links[idx]["highlights"] = hs
            return (200, json(["link": links[idx]]))
        case ("DELETE", 3, "highlights"):
            var hs = links[idx]["highlights"] as? [[String: Any]] ?? []
            guard let h = hs.firstIndex(where: { $0["id"] as? String == parts[2] }) else { return (404, json(["message": "highlight not found"])) }
            hs.remove(at: h)
            links[idx]["highlights"] = hs
            recomputeAnnotated(idx)
            return (200, json(["link": links[idx]]))
        default:
            return (404, json(["message": "Not found"]))
        }
    }

    private static func untagged(_ link: [String: Any]) -> [String: Any] {
        var l = link
        if hasNoAutoTags { l.merge(["tagPaths": [String](), "tagDetails": [[String: Any]]()]) { $1 } }
        if isUnsorted { l.merge(["folderId": "root", "userTags": [String]()]) { $1 } }
        return l
    }

    private static func recomputeAnnotated(_ idx: Int) {
        let note = links[idx]["annotation"] as? String ?? ""
        let hs = links[idx]["highlights"] as? [[String: Any]] ?? []
        links[idx]["isAnnotated"] = !note.isEmpty || !hs.isEmpty
    }

    /// `GET /api/links` leaves the corpus out and only projects
    /// `highlights.{id,exact,note}`, like the real store.
    private static func listProjection(_ link: [String: Any]) -> [String: Any] {
        var l = link
        l["corpus"] = ""
        l["highlights"] = (link["highlights"] as? [[String: Any]] ?? []).map { h in
            ["id": h["id"] ?? "", "exact": h["exact"] ?? "", "note": h["note"] ?? ""]
        }
        return l
    }

    private static func json(_ obj: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    private static let now = "2024-09-04T18:21:07.123Z"

    /// The mock user as the real server decorates it (`billing.Entitlements.Decorate`):
    /// `plan`, `features` and `billing`.
    private static func user(free: Bool) -> [String: Any] {
        // An account that buys Plus stays the same account.
        let isFreeAccount = free || (hasBoughtPlus && !isOnTrial)
        return [
            "id": isFreeAccount ? "u2" : "u1", "email": isFreeAccount ? freeEmail : "test@example.com", "firstName": "Test", "lastName": "User",
            "createdAt": now, "updatedAt": now, "token": isFreeAccount ? freeToken : "mock-token-1234", "hasSeenWelcomeTour": !isNewAccount,
            "folderTree": ["id": "root", "name": "root", "children": [["id": "6b0f2b1e-1b0a-4b0e-9c0a-0a0a0a0a0a0a", "name": "Long Reads", "children": []]]],
            "tagTree": ["name": "root", "path": "root", "count": 0, "children": hasNoAutoTags ? [] : autoTags],
            "userTags": ["to-read": 1],
            "plan": free ? "free" : "plus",
            "features": ["assistant": !free, "autoTags": !free, "summaries": !free],
            "billing": currentBilling(free: free),
            "aiConsent": aiConsent,
        ]
    }

    private static func currentBilling(free: Bool) -> [String: Any] {
        if hasBoughtPlus {
            let end = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: 365 * 24 * 3600))
            return ["enabled": true, "status": "none", "canManage": false, "sources": ["apple"], "appStore": ["status": "active", "autoRenew": true, "expiresAt": end, "sandbox": false] as [String: Any]]
        }
        return billing ?? ["enabled": true, "status": free ? "none" : "active", "canManage": !free]
    }

    private static var aiConsent: Any {
        guard let aiAllowed else { return NSNull() }
        return ["allowed": aiAllowed, "answeredAt": ISO8601DateFormatter().string(from: aiAnsweredAt)] as [String: Any]
    }

    private static let autoTags: [[String: Any]] = [["name": "Technology", "path": "Technology", "count": 2, "children": [String]()]]

    /// A conversation from when the free account still had Plus.
    private static let oldChat: [String: Any] = [
        "id": "old", "userId": "u2", "createdAt": now, "updatedAt": now, "length": 2,
        "messages": [
            ["id": "m1", "sequenceNumber": 0, "createdAt": now, "role": "user", "text": "What did I save about index cards?", "isToolUse": false],
            ["id": "m2", "sequenceNumber": 1, "createdAt": now, "role": "assistant", "text": "You saved **Mock First Link**. Want me to make a folder for it?\n\n```choices\nYes, do it\nNo thanks\n```", "isToolUse": false],
        ],
    ]

    private static func isAIRoute(method: String, path: String) -> Bool {
        switch method {
        case "POST": return path == "/api/conversations" || path == "/api/conversations/review" || path.hasSuffix("/summarize")
        case "PUT": return path.hasSuffix("/converse")
        default: return false
        }
    }

    /// A corpus comfortably over the 1024-character "has article" threshold.
    static let corpus: String = {
        let paragraphs = [
            "Index cards were the first database. Long before spreadsheets, a librarian could file a thought on a three-by-five card, slide it into a drawer, and find it again a decade later by walking her fingers along the dividers.",
            "The trick was never the card itself. It was the discipline of writing one idea per card, in your own words, and deciding where it belonged before you let it go. The filing was the thinking.",
            "Linksort borrows that discipline for the web. Every saved page is a white card with a crisp edge; folders are the dividers along the left; and the assistant on the right is the librarian who files cards for you when asked.",
            "What a card box could never do was remember the sentence that made you save the page. That is what highlights are for: a stroke of yellow on the passage that mattered, and a note beside it in your own hand.",
            "Nothing here is decorative. The cards carry the color; the interface stays white, gray, and one blue.",
            "A box of cards also has a shape of its own. You can see at a glance which dividers are thick with use and which have gone quiet, and that shape tells you something about yourself that no single card could.",
            "So the rule is simple: save generously, write a line about why, and let the dividers do the rest. The box will keep the shape of your attention long after the pages themselves have changed.",
        ]
        return paragraphs.map { "<p>\($0)</p>" }.joined(separator: "\n")
    }()

    private static let initialLinks: [[String: Any]] = [
        [
            "id": "l1", "userId": "u1", "createdAt": now, "updatedAt": now,
            "url": "https://example.com/first", "title": "Mock First Link", "description": "A description.",
            "favicon": "", "image": "", "site": "example.com", "isFavorite": true, "folderId": "root",
            "userTags": ["to-read"], "tagPaths": ["Technology"], "tagDetails": [["name": "Technology", "path": "/Technology", "confidence": 0.9]],
            "annotation": "Read this before the index-card talk.", "isAnnotated": true,
            "highlights": [[
                "id": "h1", "exact": "The filing was the thinking.", "prefix": "deciding where it belonged before you let it go.", "suffix": "Linksort borrows that discipline for the web.",
                "start": 0, "end": 0, "note": "Nice line.", "createdAt": now, "updatedAt": now,
            ]],
            "summary": "<p>Summary</p>", "isSummarized": true, "corpus": corpus, "isArticle": true,
        ],
        [
            "id": "l2", "userId": "u1", "createdAt": now, "updatedAt": now,
            "url": "https://example.com/second", "title": "Mock Second Link", "description": "",
            "favicon": "", "image": "", "site": "example.com", "isFavorite": false, "folderId": "6b0f2b1e-1b0a-4b0e-9c0a-0a0a0a0a0a0a",
            "userTags": [], "tagPaths": ["Technology"], "tagDetails": [["name": "Technology", "path": "/Technology", "confidence": 0.7]],
            "annotation": "", "isAnnotated": false, "highlights": [],
            "summary": "", "isSummarized": true, "corpus": "", "isArticle": false,
        ],
    ]
}
