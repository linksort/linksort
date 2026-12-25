import Foundation

/// Supplies the bearer token for authenticated requests.
public protocol TokenProviding: Sendable {
    func currentToken() -> String?
}

/// A tiny thread-safe box for mutable state inside `Sendable` classes.
public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    public init(_ value: Value) { self.value = value }

    public func get() -> Value {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    public func set(_ newValue: Value) {
        lock.lock(); defer { lock.unlock() }
        value = newValue
    }

    public func withValue<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}

/// HTTP client for the Linksort API.
///
/// Every authenticated request carries `Authorization: Bearer <token>`, which makes
/// the server skip CSRF checks. A `401` on any request invokes `onUnauthorized`
/// (used by the app to clear the Keychain and return to sign-in).
///
/// An answer that arrives after its session ended is dropped, whatever it says:
/// the request throws `APIError.cancelled`.
public final class APIClient: Sendable {
    public let baseURL: URL
    public let session: URLSession
    private let tokenProvider: TokenProviding
    private let unauthorizedHandler = Locked<(@Sendable () -> Void)?>(nil)
    private let upgradeRequiredHandler = Locked<(@Sendable () -> Void)?>(nil)
    private let aiConsentDeclinedHandler = Locked<(@Sendable (AIConsent?) -> Void)?>(nil)
    private let knownAIConsent = Locked<AIConsent?>(nil)

    public init(baseURL: URL = LinksortConfig.baseURL, session: URLSession = .shared, tokenProvider: TokenProviding) {
        self.baseURL = baseURL
        self.session = session
        self.tokenProvider = tokenProvider
    }

    /// Whether a request made now would carry a bearer token.
    public var hasToken: Bool { tokenProvider.currentToken()?.isEmpty == false }

    /// Called when the server answers `401`.
    public func setUnauthorizedHandler(_ handler: (@Sendable () -> Void)?) {
        unauthorizedHandler.set(handler)
    }

    /// Called whenever the server answers `402` with `upgrade_required`, so
    /// the app can refresh what the account includes.
    public func setUpgradeRequiredHandler(_ handler: (@Sendable () -> Void)?) {
        upgradeRequiredHandler.set(handler)
    }

    /// Called whenever the server answers `403` with `ai_consent_declined`:
    /// AI was turned off on another client. The handler gets the answer that
    /// was known when the request was made (`setKnownAIConsent`); the person
    /// may have answered again since.
    public func setAIConsentDeclinedHandler(_ handler: (@Sendable (AIConsent?) -> Void)?) {
        aiConsentDeclinedHandler.set(handler)
    }

    /// The account's answer about AI as the app knows it now.
    public func setKnownAIConsent(_ consent: AIConsent?) {
        knownAIConsent.set(consent)
    }

    /// Whether the token that `request` was sent with is no longer the stored
    /// one: the person has signed out since, or someone else has signed in. The
    /// answer is about the old account and must not reach the app.
    private static func hasSessionEnded(for request: URLRequest, tokenProvider: TokenProviding) -> Bool {
        guard let sent = request.value(forHTTPHeaderField: "Authorization") else { return false }
        return sent != "Bearer \(tokenProvider.currentToken() ?? "")"
    }

    /// Tells the handlers about a failed response.
    private static func report(
        _ error: APIError,
        unauthorized: Locked<(@Sendable () -> Void)?>,
        upgradeRequired: Locked<(@Sendable () -> Void)?>,
        aiConsentDeclined: Locked<(@Sendable (AIConsent?) -> Void)?>,
        knownAIConsent: AIConsent?
    ) {
        switch error {
        case .unauthorized: unauthorized.get()?()
        case .upgradeRequired: upgradeRequired.get()?()
        case .aiConsentDeclined: aiConsentDeclined.get()?(knownAIConsent)
        default: break
        }
    }

    // MARK: - JSON coding

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = DateParsing.parseRFC3339(raw) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized date: \(raw)")
        }
        return d
    }()

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    // MARK: - Request building

    public enum Method: String, Sendable { case GET, POST, PATCH, PUT, DELETE }

    public func makeURL(_ path: String, query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = path
        comps.queryItems = query.isEmpty ? nil : query
        // Keep "+" and "&" in tag paths escaped exactly like the browser does.
        if let encoded = comps.percentEncodedQuery {
            comps.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return comps.url!
    }

    private func makeRequest(
        _ method: Method,
        _ path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = "application/json",
        authenticated: Bool = true,
        token: String? = nil,
        extraHeaders: [String: String] = [:]
    ) -> URLRequest {
        var req = URLRequest(url: makeURL(path, query: query))
        req.httpMethod = method.rawValue
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if authenticated, let token = token ?? tokenProvider.currentToken(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        req.timeoutInterval = 60
        return req
    }

    private func encodeBody<B: Encodable>(_ body: B) throws -> Data {
        do { return try APIClient.encoder.encode(body) } catch { throw APIError.unknown("Could not encode request: \(error)") }
    }

    // MARK: - Execution

    /// Performs a request and returns the raw data + HTTP response, mapping
    /// transport and HTTP errors to `APIError`.
    @discardableResult
    public func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await perform(request, isForStoredSession: true)
    }

    /// `isForStoredSession: false` is for a request made with another token
    /// than the stored one. Its failures don't reach the handlers.
    private func perform(_ request: URLRequest, isForStoredSession: Bool) async throws -> (Data, HTTPURLResponse) {
        let knownAIConsent = self.knownAIConsent.get()
        func hasSessionEnded() -> Bool {
            isForStoredSession && APIClient.hasSessionEnded(for: request, tokenProvider: tokenProvider)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw APIError.cancelled
        } catch is CancellationError {
            throw APIError.cancelled
        } catch {
            if hasSessionEnded() { throw APIError.cancelled }
            throw APIError.network(error.localizedDescription)
        }
        if hasSessionEnded() { throw APIError.cancelled }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.unknown("Invalid response")
        }
        if http.statusCode >= 400 {
            let err = APIError.from(status: http.statusCode, data: data)
            if isForStoredSession {
                APIClient.report(err, unauthorized: unauthorizedHandler, upgradeRequired: upgradeRequiredHandler, aiConsentDeclined: aiConsentDeclinedHandler, knownAIConsent: knownAIConsent)
            }
            throw err
        }
        return (data, http)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try APIClient.decoder.decode(T.self, from: data) } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    private func send<T: Decodable>(
        _ type: T.Type,
        _ method: Method,
        _ path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = "application/json",
        authenticated: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> T {
        let req = makeRequest(method, path, query: query, body: body, contentType: contentType, authenticated: authenticated, extraHeaders: extraHeaders)
        let (data, _) = try await perform(req)
        return try decode(T.self, from: data)
    }

    private func sendNoContent(
        _ method: Method,
        _ path: String,
        body: Data? = nil,
        authenticated: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws {
        let req = makeRequest(method, path, body: body, authenticated: authenticated, extraHeaders: extraHeaders)
        _ = try await perform(req)
    }

    // MARK: - Auth

    /// `POST /api/users/sessions` — exempt from CSRF. Returns the user (with token).
    public func signIn(email: String, password: String) async throws -> User {
        let body = try encodeBody(SignInRequest(email: email, password: password))
        return try await send(UserEnvelope.self, .POST, "/api/users/sessions", body: body, authenticated: false).user
    }

    /// `POST /api/users` — requires an anonymous CSRF token scraped from the web app.
    public func signUp(_ request: SignUpRequest) async throws -> User {
        let csrf = try await CSRFScraper.fetchAnonymousToken(baseURL: baseURL, session: session)
        let body = try encodeBody(request)
        return try await send(UserEnvelope.self, .POST, "/api/users", body: body, authenticated: false, extraHeaders: ["X-Csrf-Token": csrf]).user
    }

    /// `POST /api/users/forgot-password` — requires an anonymous CSRF token.
    public func forgotPassword(email: String) async throws {
        let csrf = try await CSRFScraper.fetchAnonymousToken(baseURL: baseURL, session: session)
        let body = try encodeBody(ForgotPasswordRequest(email: email))
        try await sendNoContent(.POST, "/api/users/forgot-password", body: body, authenticated: false, extraHeaders: ["X-Csrf-Token": csrf])
    }

    /// `DELETE /api/users/sessions`. Harmless with a bearer token; the header only
    /// needs to be present.
    public func signOut() async throws {
        try await sendNoContent(.DELETE, "/api/users/sessions", extraHeaders: ["X-Csrf-Token": "ios"])
    }

    // MARK: - Users

    public func getUser() async throws -> User {
        try await send(UserEnvelope.self, .GET, "/api/users").user
    }

    /// `GET /api/users` as the owner of `token`, without the token having to
    /// be stored first. The web sign-in hands the app a bare token; this is
    /// how the app learns whose it is before anything reaches the Keychain,
    /// where the extensions would find it. A `401` here says the offered
    /// token is bad, not the stored one, so it does not reach
    /// `onUnauthorized`.
    public func getUser(token: String) async throws -> User {
        let req = makeRequest(.GET, "/api/users", token: token)
        let (data, _) = try await perform(req, isForStoredSession: false)
        return try decode(UserEnvelope.self, from: data).user
    }

    public func updateUser(_ request: UpdateUserRequest) async throws -> User {
        try await send(UserEnvelope.self, .PATCH, "/api/users", body: try encodeBody(request)).user
    }

    /// Records the account's answer about AI, for every client.
    public func setAIConsent(allowed: Bool) async throws -> User {
        try await send(UserEnvelope.self, .PUT, "/api/users/ai-consent", body: try encodeBody(AIConsentRequest(allowed: allowed))).user
    }

    public func deleteUser() async throws {
        try await sendNoContent(.DELETE, "/api/users")
    }

    /// `GET /api/users/download` — returns the downloaded zip bytes.
    public func downloadUserData() async throws -> Data {
        var req = makeRequest(.GET, "/api/users/download", contentType: nil)
        req.setValue("application/zip", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 300
        let (data, _) = try await perform(req)
        return data
    }

    /// `POST /api/users/import-pocket` — multipart upload of a Pocket CSV.
    public func importPocket(csv: Data, filename: String = "pocket.csv") async throws -> Int {
        let boundary = "LinksortBoundary-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: text/csv\r\n\r\n".data(using: .utf8)!)
        body.append(csv)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = makeRequest(.POST, "/api/users/import-pocket", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
        req.timeoutInterval = 300
        let (data, _) = try await perform(req)
        return try decode(ImportPocketResponse.self, from: data).imported
    }

    // MARK: - App Store purchases

    /// What to buy with StoreKit. `404` when the server doesn't sell through
    /// the App Store, `409` when the account already has a plan.
    public func startAppStorePurchase() async throws -> AppStorePurchaseStart {
        try await send(AppStorePurchaseStart.self, .POST, "/api/billing/apple/start")
    }

    /// Hands over a transaction signed by Apple. Only finish it once this
    /// returns. An ended subscription is accepted too, so reload the user.
    public func sendAppStoreTransaction(_ signedTransaction: String) async throws {
        try await sendNoContent(.POST, "/api/billing/apple/transactions", body: try encodeBody(AppStoreTransactionRequest(signedTransaction: signedTransaction)))
    }

    // MARK: - Links

    public func getLinks(_ query: LinkQuery) async throws -> [Link] {
        try await send(LinksEnvelope.self, .GET, "/api/links", query: query.queryItems).links
    }

    public func getLink(id: String) async throws -> Link {
        try await send(LinkEnvelope.self, .GET, "/api/links/\(id)").link
    }

    public func createLink(_ request: CreateLinkRequest) async throws -> LinkAndUserEnvelope {
        try await send(LinkAndUserEnvelope.self, .POST, "/api/links", body: try encodeBody(request))
    }

    public func updateLink(id: String, _ request: UpdateLinkRequest) async throws -> LinkAndUserEnvelope {
        try await send(LinkAndUserEnvelope.self, .PATCH, "/api/links/\(id)", body: try encodeBody(request))
    }

    public func deleteLink(id: String) async throws -> User {
        try await send(UserEnvelope.self, .DELETE, "/api/links/\(id)").user
    }

    public func summarizeLink(id: String) async throws -> Link {
        try await send(LinkEnvelope.self, .POST, "/api/links/\(id)/summarize", body: "{}".data(using: .utf8)).link
    }

    // MARK: - Highlights (each returns the whole updated link)

    /// `POST /api/links/{id}/highlights` (201).
    public func createHighlight(linkId: String, _ request: CreateHighlightRequest) async throws -> Link {
        try await send(LinkEnvelope.self, .POST, "/api/links/\(linkId)/highlights", body: try encodeBody(request)).link
    }

    /// `PATCH /api/links/{id}/highlights/{highlightId}`.
    public func updateHighlight(linkId: String, highlightId: String, _ request: UpdateHighlightRequest) async throws -> Link {
        try await send(LinkEnvelope.self, .PATCH, "/api/links/\(linkId)/highlights/\(highlightId)", body: try encodeBody(request)).link
    }

    /// `DELETE /api/links/{id}/highlights/{highlightId}`.
    public func deleteHighlight(linkId: String, highlightId: String) async throws -> Link {
        try await send(LinkEnvelope.self, .DELETE, "/api/links/\(linkId)/highlights/\(highlightId)").link
    }

    // MARK: - Folders

    public func createFolder(_ request: CreateFolderRequest) async throws -> User {
        try await send(UserEnvelope.self, .POST, "/api/folders", body: try encodeBody(request)).user
    }

    public func updateFolder(id: String, _ request: UpdateFolderRequest) async throws -> User {
        try await send(UserEnvelope.self, .PATCH, "/api/folders/\(id)", body: try encodeBody(request)).user
    }

    public func deleteFolder(id: String) async throws -> User {
        try await send(UserEnvelope.self, .DELETE, "/api/folders/\(id)").user
    }

    // MARK: - Conversations

    public func getConversations(page: Int = 0, size: Int? = nil) async throws -> [Conversation] {
        var q = [URLQueryItem(name: "page", value: String(page))]
        if let size { q.append(URLQueryItem(name: "size", value: String(size))) }
        return try await send(ConversationsEnvelope.self, .GET, "/api/conversations", query: q).conversations
    }

    public func createConversation() async throws -> Conversation {
        try await send(ConversationEnvelope.self, .POST, "/api/conversations", body: "{}".data(using: .utf8)).conversation
    }

    /// `POST /api/conversations/review` — starts an automatic review of the
    /// links saved since the user's last review. Returns `nil` on 204 (not
    /// eligible: fewer than 3 new links or last review < 4h ago).
    public func startLinkReview() async throws -> LinkReview? {
        let req = makeRequest(.POST, "/api/conversations/review", body: "{}".data(using: .utf8))
        let (data, http) = try await perform(req)
        if http.statusCode == 204 || data.isEmpty { return nil }
        return try decode(LinkReview.self, from: data)
    }

    public func getConversation(id: String, page: Int = 0, size: Int? = nil) async throws -> Conversation {
        var q = [URLQueryItem(name: "page", value: String(page))]
        if let size { q.append(URLQueryItem(name: "size", value: String(size))) }
        return try await send(ConversationEnvelope.self, .GET, "/api/conversations/\(id)", query: q).conversation
    }

    /// `PUT /api/conversations/{id}/converse` — streams newline-delimited JSON
    /// events. Cancelling the consuming task aborts the request.
    public func converse(conversationId: String, _ request: ConverseRequest) -> AsyncThrowingStream<ConverseEvent, Error> {
        let body: Data
        do { body = try encodeBody(request) } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let req: URLRequest = {
            var r = makeRequest(.PUT, "/api/conversations/\(conversationId)/converse", body: body)
            r.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
            r.timeoutInterval = 300
            return r
        }()
        let session = self.session
        let tokenProvider = self.tokenProvider
        let unauthorizedHandler = self.unauthorizedHandler
        let upgradeRequiredHandler = self.upgradeRequiredHandler
        let aiConsentDeclinedHandler = self.aiConsentDeclinedHandler
        let knownAIConsent = self.knownAIConsent.get()

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: req)
                    if APIClient.hasSessionEnded(for: req, tokenProvider: tokenProvider) { throw APIError.cancelled }
                    guard let http = response as? HTTPURLResponse else { throw APIError.unknown("Invalid response") }
                    if http.statusCode >= 400 {
                        var data = Data()
                        for try await b in bytes { data.append(b) }
                        let err = APIError.from(status: http.statusCode, data: data)
                        APIClient.report(err, unauthorized: unauthorizedHandler, upgradeRequired: upgradeRequiredHandler, aiConsentDeclined: aiConsentDeclinedHandler, knownAIConsent: knownAIConsent)
                        throw err
                    }
                    var buffer = NDJSONLineBuffer()
                    var chunk = Data()
                    for try await byte in bytes {
                        chunk.append(byte)
                        if byte == UInt8(ascii: "\n") {
                            for line in buffer.append(chunk) {
                                if let event = try? APIClient.decoder.decode(ConverseEvent.self, from: line) {
                                    continuation.yield(event)
                                }
                            }
                            chunk.removeAll(keepingCapacity: true)
                        }
                        try Task.checkCancellation()
                    }
                    if !chunk.isEmpty {
                        for line in buffer.append(chunk) {
                            if let event = try? APIClient.decoder.decode(ConverseEvent.self, from: line) {
                                continuation.yield(event)
                            }
                        }
                    }
                    if let tail = buffer.flush(), let event = try? APIClient.decoder.decode(ConverseEvent.self, from: tail) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: APIError.cancelled)
                } catch let urlError as URLError where urlError.code == .cancelled {
                    continuation.finish(throwing: APIError.cancelled)
                } catch let apiError as APIError {
                    continuation.finish(throwing: apiError)
                } catch {
                    let hasEnded = APIClient.hasSessionEnded(for: req, tokenProvider: tokenProvider)
                    continuation.finish(throwing: hasEnded ? APIError.cancelled : APIError.network(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Date parsing

public enum DateParsing {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Parses RFC3339 timestamps as produced by Go (`2024-09-04T18:21:07.123Z`,
    /// with or without fractional seconds, with `Z` or a numeric offset).
    public static func parseRFC3339(_ raw: String) -> Date? {
        if let d = try? fractional.parse(raw) { return d }
        if let d = try? plain.parse(raw) { return d }
        // Go may emit more than 3 fractional digits; trim to milliseconds.
        if let dot = raw.firstIndex(of: "."), let tzIdx = raw[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let frac = raw[raw.index(after: dot)..<tzIdx]
            let trimmed = String(raw[..<dot]) + "." + String(frac.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) + String(raw[tzIdx...])
            return try? fractional.parse(trimmed)
        }
        return nil
    }
}
