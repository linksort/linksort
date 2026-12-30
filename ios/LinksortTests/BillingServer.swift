import Foundation
import XCTest
import LinksortKit
@testable import Linksort

/// The server's side of an App Store purchase, for `PlusPurchasesTests` and
/// `StoreKitPurchaseTests`: `start`, `transactions` and the user.
final class BillingServer: URLProtocol, @unchecked Sendable {
    struct State {
        var hasPlus = false
        var billing: [String: Any] = ["enabled": true, "status": "none", "canManage": false]
        /// 0 is a dropped connection.
        var startStatus = 200
        var transactionStatus = 204
        var userStatus = 200
        var message = "Refused."
        /// Whether an accepted transaction gives the account Plus.
        var acceptingGivesPlus = true
        /// Seconds before a transaction is answered.
        var transactionDelay: TimeInterval = 0
        /// Seconds before the user is answered, as it was when asked for.
        var userDelay: TimeInterval = 0
        var productID = "com.linksort.plus.yearly"
        var tokens = ["token-a": "a", "token-b": "b"]
        /// Every request in order.
        var log: [(path: String, token: String, transaction: String?)] = []
    }

    static let tokenA = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    static let tokenB = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
    static let state = Locked(State())

    static func reset() { state.set(State()) }
    static func set(_ change: (inout State) -> Void) { state.withValue { change(&$0) } }
    static func count(_ path: String) -> Int { state.get().log.filter { $0.path == path }.count }
    static var sent: [String] { state.get().log.compactMap(\.transaction) }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BillingServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        let bearer = (request.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: "")
        let body = Self.body(of: request)
        let (status, answer, delay) = Self.state.withValue { state -> (Int, [String: Any], TimeInterval) in
            state.log.append((path, bearer, body?["signedTransaction"] as? String))
            let id = state.tokens[bearer] ?? "a"
            switch path {
            case "/api/billing/apple/start":
                guard state.startStatus == 200 else { return (state.startStatus, ["message": state.message], 0) }
                return (200, ["productId": state.productID, "appAccountToken": (id == "a" ? Self.tokenA : Self.tokenB).uuidString.lowercased()], 0)
            case "/api/billing/apple/transactions":
                guard state.transactionStatus == 204 else { return (state.transactionStatus, ["message": state.message], state.transactionDelay) }
                if state.acceptingGivesPlus {
                    state.hasPlus = true
                    state.billing["appStore"] = ["status": "active", "autoRenew": true]
                    state.billing["trialEndsAt"] = nil
                }
                return (204, [:], state.transactionDelay)
            case "/api/users", "/api/users/sessions":
                guard state.userStatus == 200 else { return (state.userStatus, ["message": state.message], 0) }
                let owner = path == "/api/users/sessions" ? "b" : id
                let has = state.hasPlus
                return (200, ["user": [
                    "id": owner, "email": "\(owner)@example.com", "firstName": "Sam", "token": "token-\(owner)", "hasSeenWelcomeTour": true,
                    // Billing changes leave the date as it is.
                    "updatedAt": "2026-01-02T03:04:05Z",
                    "features": ["assistant": has, "autoTags": has, "summaries": has], "billing": state.billing,
                ] as [String: Any]], state.userDelay)
            default:
                return (404, ["message": "Not found"], 0)
            }
        }
        let data = status == 204 ? Data() : try! JSONSerialization.data(withJSONObject: answer)
        let deliver: @Sendable () -> Void = { [self] in
            guard status != 0 else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: deliver) } else { deliver() }
    }

    private static func body(of request: URLRequest) -> [String: Any]? {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[0..<n]) }
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

extension XCTestCase {
    @MainActor
    func eventually(_ what: String, seconds: Double = 5, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out waiting until \(what)", file: file, line: line)
    }
}
