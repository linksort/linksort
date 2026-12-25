import Foundation
import Network

/// A tiny HTTP/1.1 server hosted *inside the UI-test runner* so that the app
/// **and its extensions** (separate processes that can't see `MockServer`)
/// talk to one backend over loopback. Just enough of the Linksort API for
/// sign-in, the home screen and saving a link; it records every request with
/// its `Authorization` header so a test can assert *which account* a save
/// was made with.
///
/// Known accounts: `a@example.com` → `token-a`, `b@example.com` → `token-b`,
/// both with Linksort Plus, and `free@example.com` → `token-free` on the free
/// plan; `setPlan` changes an account's plan while the test runs. Any password
/// works. It also serves `/page`, a plain HTML page to share.
final class FakeLinksortServer: @unchecked Sendable {
    struct Request: Equatable {
        var method: String
        var path: String
        var authorization: String?
        var body: Data
    }

    private(set) var port: UInt16 = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeLinksortServer")
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var connectionLog: [String] = []
    private var plans: [String: String] = ["free@example.com": "free"]
    private var aiAnswers: [String: Bool?] = [:]

    /// Accounts have allowed AI unless set otherwise; `nil` is unanswered.
    func setAIAllowed(_ allowed: Bool?, for email: String) {
        lock.lock(); defer { lock.unlock() }
        aiAnswers[email] = .some(allowed)
    }

    private func aiConsent(for email: String) -> Any {
        lock.lock(); defer { lock.unlock() }
        let answer: Bool? = aiAnswers[email] ?? true
        guard let allowed = answer else { return NSNull() }
        return ["allowed": allowed, "answeredAt": Self.now] as [String: Any]
    }

    /// The plan the server reports for the account from now on (`"plus"` or `"free"`).
    func setPlan(_ plan: String, for email: String) {
        lock.lock(); defer { lock.unlock() }
        plans[email] = plan
    }

    private func plan(for email: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return plans[email] ?? "plus"
    }

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    /// One line per accepted connection — handy when Safari refuses to load.
    var connections: [String] {
        lock.lock(); defer { lock.unlock() }
        return connectionLog
    }

    private func log(_ line: String) {
        lock.lock(); connectionLog.append(line); lock.unlock()
    }

    /// Whether each save asked for no AI, in order.
    var savesWithoutAI: [Bool] {
        requests.filter { $0.method == "POST" && $0.path == "/api/links" }.map {
            ((try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any])?["noAI"] as? Bool == true
        }
    }

    /// `POST /api/links` requests in order, with the bearer token used.
    var savedLinkTokens: [String?] {
        requests.filter { $0.method == "POST" && $0.path == "/api/links" }.map { bearer($0.authorization) }
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    var pageURL: URL { baseURL.appendingPathComponent("page") }

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        var failure: Error?
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.port = self?.listener.port?.rawValue ?? 0
                ready.signal()
            case let .failed(error):
                failure = error
                ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(on: connection, buffered: Data())
        }
        listener.start(queue: queue)
        if ready.wait(timeout: .now() + 10) == .timedOut { throw NSError(domain: "FakeLinksortServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "listener never became ready"]) }
        if let failure { throw failure }
    }

    func stop() { listener.cancel() }

    // MARK: - HTTP plumbing

    private func receive(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffered
            if let data { buffer.append(data) }
            // Safari tries HTTPS first and only falls back to HTTP once the TLS
            // attempt *fails*; a ClientHello (0x16) must be refused, not left hanging.
            if let first = buffer.first, !(0x41...0x5A).contains(first) {
                self.log("refused non-HTTP connection starting 0x\(String(first, radix: 16))")
                connection.cancel()
                return
            }
            if let (request, _) = Self.parse(buffer) {
                let (status, contentType, body) = self.route(request)
                self.log("\(request.method) \(request.path) → \(status)")
                self.respond(on: connection, status: status, contentType: contentType, body: body)
            } else if isComplete || error != nil {
                self.log("connection closed before a full request (\(buffer.count) bytes)\(error.map { ": \($0)" } ?? "")")
                connection.cancel()
            } else {
                self.receive(on: connection, buffered: buffer)
            }
        }
    }

    /// Returns the request once the head and the whole `Content-Length` body are in.
    private static func parse(_ buffer: Data) -> (Request, Int)? {
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: buffer[buffer.startIndex..<headEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.first?.split(separator: " ").map(String.init) ?? []
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return nil }
        let body = buffer[bodyStart..<(bodyStart + length)]
        let path = URLComponents(string: requestLine[1])?.path ?? requestLine[1]
        return (Request(method: requestLine[0], path: path, authorization: headers["authorization"], body: Data(body)), bodyStart + length)
    }

    private func respond(on connection: NWConnection, status: Int, contentType: String, body: Data) {
        var head = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: - Routes

    private func bearer(_ authorization: String?) -> String? {
        guard let authorization, authorization.lowercased().hasPrefix("bearer ") else { return nil }
        return String(authorization.dropFirst("bearer ".count))
    }

    private static let accounts: [String: String] = ["a@example.com": "token-a", "b@example.com": "token-b", "free@example.com": "token-free"]

    private func route(_ request: Request) -> (Int, String, Data) {
        lock.lock(); recorded.append(request); lock.unlock()

        func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
        let unauthorized = (401, "application/json", json(["message": "Unauthorized"]))
        let token = bearer(request.authorization)
        let email = Self.accounts.first { $0.value == token }?.key

        switch (request.method, request.path) {
        case ("GET", "/page"):
            let html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Fake page</title></head><body><h1>Fake page</h1><p>Shared from the end-to-end test.</p></body></html>"
            return (200, "text/html; charset=utf-8", Data(html.utf8))
        case ("POST", "/api/users/sessions"):
            let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            guard let email = body["email"] as? String, let token = Self.accounts[email] else {
                return (400, "application/json", json(["message": "Invalid credentials given."]))
            }
            return (201, "application/json", json(["user": user(email: email, token: token)]))
        case ("DELETE", "/api/users/sessions"):
            return (204, "application/json", Data())
        case ("GET", "/api/users"):
            guard let email, let token else { return unauthorized }
            return (200, "application/json", json(["user": user(email: email, token: token)]))
        case ("PUT", "/api/users/ai-consent"):
            guard let email, let token else { return unauthorized }
            let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            setAIAllowed(body["allowed"] as? Bool, for: email)
            return (200, "application/json", json(["user": user(email: email, token: token)]))
        case ("GET", "/api/links"):
            guard email != nil else { return unauthorized }
            return (200, "application/json", json(["links": [Self.link(url: pageURL.absoluteString)]]))
        case ("POST", "/api/links"):
            guard let email, let token else { return unauthorized }
            let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            let link = Self.link(url: body["url"] as? String ?? "", title: body["title"] as? String)
            return (201, "application/json", json(["link": link, "user": user(email: email, token: token)]))
        case ("GET", "/api/conversations"):
            guard email != nil else { return unauthorized }
            return (200, "application/json", json(["conversations": []]))
        case ("POST", "/api/conversations/review"):
            guard email != nil else { return unauthorized }
            return (204, "application/json", Data())
        default:
            return (404, "application/json", json(["message": "Not found"]))
        }
    }

    private static let now = "2024-09-04T18:21:07.123Z"

    private func user(email: String, token: String) -> [String: Any] {
        let plan = plan(for: email)
        let hasPlus = plan != "free"
        return [
            "id": "u-" + email, "email": email, "firstName": String(email.prefix(1)).uppercased(), "lastName": "Tester",
            "createdAt": Self.now, "updatedAt": Self.now, "token": token, "hasSeenWelcomeTour": true,
            "folderTree": ["id": "root", "name": "root", "children": [["id": "f1", "name": "Long Reads", "children": []]]],
            "tagTree": ["name": "root", "path": "root", "count": 0, "children": []],
            "userTags": [:],
            "plan": plan,
            "features": ["assistant": hasPlus, "autoTags": hasPlus, "summaries": hasPlus],
            "aiConsent": aiConsent(for: email),
        ]
    }

    private static func link(url: String, title: String? = nil) -> [String: Any] {
        [
            "id": "l1", "userId": "u1", "createdAt": now, "updatedAt": now,
            "url": url, "title": title ?? "Fake page", "description": "",
            "favicon": "", "image": "", "site": "127.0.0.1", "isFavorite": false, "folderId": "root",
            "userTags": [], "tagPaths": [], "tagDetails": [], "annotation": "", "isAnnotated": false, "highlights": [],
            "summary": "", "isSummarized": true, "corpus": "", "isArticle": false,
        ]
    }
}
