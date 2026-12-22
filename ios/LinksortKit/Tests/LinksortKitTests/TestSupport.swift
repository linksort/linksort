import Foundation
import XCTest
@testable import LinksortKit

private final class FixturesToken {}

/// Loads JSON fixtures. Works both under `swift test` (SwiftPM resource bundle,
/// `Fixtures/` subdirectory) and when these sources are compiled into the Xcode
/// `LinksortTests` bundle (files flattened into the bundle root).
enum Fixtures {
    static func data(_ name: String) throws -> Data {
        let parts = name.split(separator: ".")
        let base = String(parts.dropLast().joined(separator: "."))
        let ext = String(parts.last ?? "")
        var candidates: [Bundle] = [Bundle(for: FixturesToken.self)]
        #if SWIFT_PACKAGE
        candidates.insert(Bundle.module, at: 0)
        #endif
        for bundle in candidates {
            if let url = bundle.url(forResource: base, withExtension: ext, subdirectory: "Fixtures") ?? bundle.url(forResource: base, withExtension: ext) {
                return try Data(contentsOf: url)
            }
        }
        throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing fixture \(name)"])
    }
}

/// A URLProtocol that answers requests from an in-memory table so the API client
/// can be exercised without a network.
final class MockURLProtocol: URLProtocol {
    struct Stub {
        var status: Int
        var body: Data
        var headers: [String: String] = ["Content-Type": "application/json"]
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Stub)?
    nonisolated(unsafe) static var recorded: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var req = request
        // Body streams aren't materialized into httpBody for URLSession; read it.
        if req.httpBody == nil, let stream = req.httpBodyStream {
            stream.open()
            var data = Data()
            let bufSize = 4096
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
            defer { buf.deallocate() }
            while stream.hasBytesAvailable {
                let n = stream.read(buf, maxLength: bufSize)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            req.httpBody = data
        }
        MockURLProtocol.recorded.append(req)
        guard let handler = MockURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let stub = handler(req)
        let response = HTTPURLResponse(url: req.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func reset() {
        handler = nil
        recorded = []
    }
}

func makeClient(token: String? = "tok") -> APIClient {
    APIClient(baseURL: URL(string: "https://linksort.test")!, session: MockURLProtocol.makeSession(), tokenProvider: InMemoryKeychain(token: token))
}

extension URLRequest {
    var bodyJSON: [String: Any]? {
        guard let httpBody else { return nil }
        return try? JSONSerialization.jsonObject(with: httpBody) as? [String: Any]
    }
}
