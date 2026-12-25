import JavaScriptCore
import XCTest

/// Runs the Safari extension's own scripts against a stubbed browser and
/// checks what a save sends.
final class SafariExtensionScriptTests: XCTestCase {
    /// The body of the save, with `host` as the app's answer to `getToken`
    /// (`null` when native messaging is unavailable).
    private func savedBody(host: String) async throws -> [String: Any] {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SafariExtension/Resources")
        let context = try XCTUnwrap(JSContext())
        var exception: String?
        context.exceptionHandler = { _, value in exception = value?.toString() }
        context.evaluateScript("""
        var window = this, saved = null;
        var document = { querySelector: () => ({}) };
        function Headers(h) { return h; }
        var chrome = {
          runtime: { sendNativeMessage: (id, message, reply) => { reply(\(host)); } },
          storage: { local: { get: (keys, reply) => reply({ token: "stored" }), set: (values, done) => done() } },
          tabs: { query: (q, reply) => reply([{ url: "https://e.com/a", title: "A" }]) },
        };
        function fetch(url, options) { saved = options.body; return new Promise(() => {}); }
        """)
        for name in ["token.js", "popover.js"] {
            context.evaluateScript(try String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8))
        }
        for _ in 0..<100 where context.objectForKeyedSubscript("saved").isNull {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(exception)
        let body = try XCTUnwrap(context.objectForKeyedSubscript("saved").toString())
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    }

    func testASaveAsksForNoAIUnlessTheAppSaysItIsAllowed() async throws {
        let allowed = try await savedBody(host: #"{ token: "t", allowsAI: true }"#)
        XCTAssertEqual(allowed["url"] as? String, "https://e.com/a")
        XCTAssertNil(allowed["noAI"])
        for host in [#"{ token: "t", allowsAI: false }"#, #"{ token: "t" }"#, "null"] {
            let body = try await savedBody(host: host)
            XCTAssertEqual(body["url"] as? String, "https://e.com/a", host)
            XCTAssertEqual(body["noAI"] as? Bool, true, host)
        }
    }
}
