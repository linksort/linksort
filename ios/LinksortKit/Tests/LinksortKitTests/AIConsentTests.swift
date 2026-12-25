import XCTest
@testable import LinksortKit

final class AIConsentTests: XCTestCase {
    private func user(_ consent: String?, features: String = #"{"assistant":true,"autoTags":true,"summaries":true}"#) throws -> User {
        let field = consent.map { #","aiConsent":\#($0)"# } ?? ""
        return try APIClient.decoder.decode(User.self, from: Data(#"{"id":"u1","token":"token-a","features":\#(features)\#(field)}"#.utf8))
    }

    func testOnlyAClearYesAllowsAI() throws {
        let cases: [(String?, AIAccess)] = [
            (nil, .unanswered),
            ("null", .unanswered),
            (#""yes""#, .unanswered),
            (#"{"allowed":false,"answeredAt":"2026-01-02T03:04:05Z"}"#, .declined),
            (#"{"allowed":true,"answeredAt":"2026-01-02T03:04:05Z"}"#, .allowed),
        ]
        for (json, access) in cases {
            let account = try user(json)
            for feature in UserFeature.allCases { XCTAssertEqual(account.access(to: feature), access, json ?? "absent") }
            XCTAssertEqual(account.allowsAI, access == .allowed, json ?? "absent")
            XCTAssertEqual(account.needsAIConsent, access == .unanswered, json ?? "absent")
        }
    }

    /// A free account isn't asked, and an old "yes" doesn't give it Plus.
    func testThePlanComesBeforeConsent() throws {
        let none = #"{"assistant":false,"autoTags":false,"summaries":false}"#
        XCTAssertFalse(try user("null", features: none).needsAIConsent)
        XCTAssertEqual(try user("null", features: none).access(to: .assistant), .needsPlus)
        XCTAssertEqual(try user(#"{"allowed":true}"#, features: none).access(to: .assistant), .needsPlus)

        let one = try user("null", features: #"{"summaries":true}"#)
        XCTAssertTrue(one.needsAIConsent)
        XCTAssertEqual(one.access(to: .summaries), .unanswered)
        XCTAssertEqual(one.access(to: .assistant), .needsPlus)
    }

    /// Responses can arrive out of order: the newest answer wins, and only
    /// within one account.
    func testTheNewestAnswerIsKept() throws {
        let yes = #"{"allowed":true,"answeredAt":"2026-01-02T03:04:05Z"}"#
        let laterNo = #"{"allowed":false,"answeredAt":"2026-01-02T03:04:05.5Z"}"#
        let cases: [(known: String, incoming: String, kept: AIAccess)] = [
            (yes, "null", .allowed),
            (laterNo, "null", .declined),
            (laterNo, yes, .declined),
            (yes, laterNo, .declined),
            ("null", yes, .allowed),
            ("null", "null", .unanswered),
        ]
        for (known, incoming, kept) in cases {
            let merged = try user(incoming).keepingNewestAIConsent(from: try user(known))
            XCTAssertEqual(merged.access(to: .assistant), kept, "\(incoming) after \(known)")
        }

        // Everything else comes from the incoming user.
        var renamed = try user("null")
        renamed.firstName = "New"
        XCTAssertEqual(renamed.keepingNewestAIConsent(from: try user(yes)).firstName, "New")

        var other = try user(yes)
        other.id = "u2"
        XCTAssertNil(try user("null").keepingNewestAIConsent(from: other).aiConsent)
        XCTAssertNil(try user("null").keepingNewestAIConsent(from: nil).aiConsent)
    }

    /// The user the server saved last is kept, with the newest answer about AI.
    func testTheNewestUserIsKept() throws {
        func saved(_ name: String, at date: String, id: String = "u1", consent: String = "null") throws -> User {
            try APIClient.decoder.decode(User.self, from: Data(#"{"id":"\#(id)","firstName":"\#(name)","updatedAt":"\#(date)","aiConsent":\#(consent)}"#.utf8))
        }
        let known = try saved("Known", at: "2026-01-02T03:04:05.123456789Z", consent: #"{"allowed":true,"answeredAt":"2026-01-02T03:04:05Z"}"#)
        let cases: [(incoming: String, kept: String)] = [
            ("2026-01-02T03:04:04Z", "Known"),
            ("2026-01-02T03:04:05.1Z", "Known"),
            // The same save, read back: the plan can change without a new date.
            ("2026-01-02T03:04:05.123Z", "Incoming"),
            ("2026-01-02T03:04:06Z", "Incoming"),
        ]
        for (incoming, kept) in cases {
            let merged = try saved("Incoming", at: incoming).keepingNewest(from: known)
            XCTAssertEqual(merged.firstName, kept, incoming)
            XCTAssertTrue(merged.allowsAI, incoming)
        }

        let older = try saved("Incoming", at: "2026-01-02T03:04:04Z", consent: #"{"allowed":false,"answeredAt":"2026-01-02T03:04:07Z"}"#)
        XCTAssertEqual(older.keepingNewest(from: known).aiConsent?.allowed, false)
        XCTAssertEqual(try saved("Incoming", at: "2026-01-02T03:04:04Z", id: "u2").keepingNewest(from: known).firstName, "Incoming")
        XCTAssertEqual(older.keepingNewest(from: nil).firstName, "Incoming")
    }

    private func makeRecord() -> AIConsentRecord {
        let suite = "AIConsentTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return AIConsentRecord(defaults: defaults)
    }

    /// The extensions know only a token. The app's yes counts for the token of
    /// the account that gave it, and goes with a no or a sign-out.
    func testTheRecordAllowsAIOnlyForTheAccountThatSaidYes() throws {
        let record = makeRecord()
        XCTAssertFalse(record.allowsAI(token: "token-a"))
        record.update(for: try user(#"{"allowed":true}"#))
        XCTAssertTrue(record.allowsAI(token: "token-a"))
        XCTAssertFalse(record.allowsAI(token: "token-b"))
        XCTAssertFalse(record.allowsAI(token: nil))

        for next in [try user(#"{"allowed":false}"#), try user("null"), nil] {
            record.update(for: try user(#"{"allowed":true}"#))
            record.update(for: next)
            XCTAssertFalse(record.allowsAI(token: "token-a"))
        }
    }

    func testAnUnreadableRecordAllowsNothing() throws {
        let record = makeRecord()
        for junk in [Data([1, 2]), ["token-a"], true, ""] as [Any] {
            UserDefaults(suiteName: "AIConsentTests")!.set(junk, forKey: AIConsentRecord.key)
            XCTAssertFalse(record.allowsAI(token: "token-a"))
        }
    }

    func testTheSafariExtensionIsToldWhetherAIIsAllowed() throws {
        let record = makeRecord()
        let keychain = InMemoryKeychain(token: "token-a")
        let host = SafariExtensionHost(keychain: keychain, consent: record)
        XCTAssertEqual(host.reply(to: ["type": "getToken"])["allowsAI"] as? Bool, false)
        record.update(for: try user(#"{"allowed":true}"#))
        let reply = host.reply(to: ["type": "getToken"])
        XCTAssertEqual(reply["token"] as? String, "token-a")
        XCTAssertEqual(reply["allowsAI"] as? Bool, true)

        // The extension's own form signs in as someone else.
        XCTAssertEqual(host.reply(to: ["type": "setToken", "token": "token-b"])["ok"] as? Bool, true)
        XCTAssertEqual(host.reply(to: ["type": "getToken"])["allowsAI"] as? Bool, false)

        _ = host.reply(to: ["type": "clearToken"])
        XCTAssertNil(keychain.getToken())
        XCTAssertFalse(record.allowsAI(token: "token-a"))
        XCTAssertTrue(host.reply(to: ["type": "getToken"])["token"] is NSNull)
        XCTAssertNotNil(host.reply(to: ["type": "nope"])["error"])
    }
}
