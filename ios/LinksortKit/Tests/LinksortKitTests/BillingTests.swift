import XCTest
@testable import LinksortKit

final class BillingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    private func billing(_ json: String) throws -> Billing? {
        try APIClient.decoder.decode(User.self, from: Data(#"{"id":"u1","billing":\#(json)}"#.utf8)).billing
    }

    func testReadsAnAppStoreSubscription() throws {
        let billing = try XCTUnwrap(billing(#"{"enabled":true,"canManage":false,"status":"none","sources":["apple"],"appStore":{"status":"grace_period","autoRenew":true,"expiresAt":"2027-01-02T03:04:05Z","sandbox":true}}"#))
        XCTAssertTrue(billing.enabled)
        XCTAssertEqual(billing.status, .none)
        XCTAssertEqual(billing.appStore, AppStoreBilling(status: .gracePeriod, autoRenew: true, expiresAt: DateParsing.parseRFC3339("2027-01-02T03:04:05Z"), sandbox: true))
    }

    func testReadsAWebSubscription() throws {
        let billing = try XCTUnwrap(billing(#"{"enabled":true,"status":"past_due","currentPeriodEnd":"2027-01-02T03:04:05Z","cancelAtPeriodEnd":true}"#))
        XCTAssertEqual(billing.status, .pastDue)
        XCTAssertEqual(billing.currentPeriodEnd, DateParsing.parseRFC3339("2027-01-02T03:04:05Z"))
        XCTAssertTrue(billing.cancelAtPeriodEnd)
        XCTAssertNil(billing.appStore)
    }

    func testReadsATrial() throws {
        let billing = try XCTUnwrap(billing(#"{"enabled":true,"status":"none","trialEndsAt":"2027-01-02T03:04:05Z"}"#))
        XCTAssertEqual(billing.trialEndsAt, DateParsing.parseRFC3339("2027-01-02T03:04:05Z"))
        XCTAssertNil(try self.billing(#"{"enabled":true,"trialEndsAt":"0001-01-01T00:00:00Z"}"#)?.trialEndsAt)
    }

    /// On trial the features work, and Plus can still be bought.
    func testATrialIsNotOwned() {
        func user(_ features: UserFeatures, _ billing: Billing?) -> User {
            User(id: "a", email: "", firstName: "", token: "", features: features, billing: billing)
        }
        let trial = Billing(trialEndsAt: Date())
        XCTAssertTrue(user(.all, trial).hasPlus)
        XCTAssertFalse(user(.all, trial).ownsPlus)
        XCTAssertTrue(user(.all, Billing()).ownsPlus)
        XCTAssertTrue(user(.all, nil).ownsPlus)
        XCTAssertFalse(user(.none, Billing()).ownsPlus)
    }

    /// A server that changes must not lock anyone out of the app.
    func testUnreadableBillingNeverFailsTheUser() throws {
        XCTAssertNil(try APIClient.decoder.decode(User.self, from: Data(#"{"id":"u1"}"#.utf8)).billing)
        XCTAssertNil(try billing("null"))
        XCTAssertNil(try billing(#""yes""#))
        XCTAssertEqual(try billing("{}")?.enabled, false)
        XCTAssertEqual(try billing(#"{"enabled":true,"status":"paused","currentPeriodEnd":"soon","appStore":7}"#), Billing(status: .unknown))
        XCTAssertEqual(try billing(#"{"enabled":true,"appStore":{"status":"new","expiresAt":"0001-01-01T00:00:00Z"}}"#)?.appStore, AppStoreBilling(status: .unknown))
    }

    func testWhetherAppleBillsAgain() {
        let cases: [(AppStoreBilling.Status, Bool, billed: Bool, ongoing: Bool)] = [
            (.active, true, true, true), (.active, false, false, true),
            (.gracePeriod, true, true, true), (.billingRetry, true, true, true),
            (.expired, false, false, false), (.expired, true, false, true),
            (.revoked, false, false, false),
        ]
        for (status, autoRenew, billed, ongoing) in cases {
            let appStore = AppStoreBilling(status: status, autoRenew: autoRenew)
            XCTAssertEqual(appStore.willBeBilledAgain, billed, "\(status) \(autoRenew)")
            XCTAssertEqual(appStore.isOngoing, ongoing, "\(status) \(autoRenew)")
        }
    }

    func testStartingAPurchase() async throws {
        MockURLProtocol.handler = { _ in .init(status: 200, body: Data(#"{"productId":"com.linksort.plus.yearly","appAccountToken":"6f1f7c1e-6f0f-4d0e-9a55-0d6f3f1f2a10"}"#.utf8)) }
        let start = try await makeClient().startAppStorePurchase()
        XCTAssertEqual(start.productId, "com.linksort.plus.yearly")
        XCTAssertEqual(start.appAccountToken, UUID(uuidString: "6F1F7C1E-6F0F-4D0E-9A55-0D6F3F1F2A10"))
        let request = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/billing/apple/start")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testSendingATransaction() async throws {
        MockURLProtocol.handler = { _ in .init(status: 204, body: Data()) }
        try await makeClient().sendAppStoreTransaction("header.payload.signature")
        let request = try XCTUnwrap(MockURLProtocol.recorded.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/billing/apple/transactions")
        XCTAssertEqual(request.bodyJSON?["signedTransaction"] as? String, "header.payload.signature")
    }
}
