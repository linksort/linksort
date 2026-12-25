import StoreKit
import StoreKitTest
import XCTest
import LinksortKit
@testable import Linksort

/// The purchase code against StoreKit itself, with the products of
/// `Linksort.storekit` and a fake Linksort server. Nothing reaches Apple.
///
/// StoreKitTest offers no products on some simulator versions (iOS 26.4 and
/// 26.5 when started by `xcodebuild`). The tests skip there, or fail with
/// `TEST_RUNNER_STOREKIT_REQUIRED=1`. All tests share one App Store, so don't
/// run them in parallel.
@MainActor
final class StoreKitPurchaseTests: XCTestCase {
    private let productID = "com.linksort.plus.yearly"
    private var appStore: SKTestSession!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        BillingServer.reset()
        defaults = UserDefaults(suiteName: "StoreKitPurchaseTests")
        defaults.removePersistentDomain(forName: "StoreKitPurchaseTests")
        let bundled = Bundle(for: StoreKitPurchaseTests.self).url(forResource: "Linksort", withExtension: "storekit")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Linksort.storekit")
        appStore = try SKTestSession(contentsOf: bundled ?? source)
        appStore.resetToDefaultState()
        appStore.clearTransactions()
        appStore.disableDialogs = true
        let products = (try? await Product.products(for: [productID])) ?? []
        if products.isEmpty {
            let reason = "StoreKitTest offers no products on this simulator."
            if ProcessInfo.processInfo.environment["STOREKIT_REQUIRED"] == "1" { XCTFail(reason) }
            throw XCTSkip(reason)
        }
    }

    override func tearDown() async throws {
        appStore?.resetToDefaultState()
        appStore?.clearTransactions()
        appStore = nil
    }

    /// Signed in as A. Another call is another launch on the same device.
    private func launch() async -> AppState {
        let app = AppState(keychain: InMemoryKeychain(token: "token-a"), session: BillingServer.makeSession(), appStore: StoreKitClient(), accountTokens: AppAccountTokens(defaults: defaults))
        app.purchases.retryDelays = []
        app.purchases.startListening()
        await app.bootstrap()
        XCTAssertEqual(app.session, .signedIn)
        return app
    }

    private func launchWithOffer() async -> AppState {
        let app = await launch()
        app.purchases.loadOffer()
        await eventually("the offer is there", seconds: 15) { app.purchases.offer != nil }
        return app
    }

    private func launchAndBuy() async -> AppState {
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(app.store.user?.hasPlus, true)
        expectOnePurchaseSent()
        return app
    }

    /// StoreKit may report a purchase before it returns, and then the app sends
    /// it twice.
    private func expectOnePurchaseSent(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(sent.count, BillingServer.sent.count, "readable", file: file, line: line)
        XCTAssertEqual(Set(sent.map { $0["transactionId"] as? String }).count, 1, "one transaction", file: file, line: line)
    }

    private func unfinishedCount() async -> Int { await StoreKitClient().unfinishedTransactions().count }

    /// What the server would read from a signed transaction.
    private func payload(of signed: String) throws -> [String: Any] {
        let parts = signed.split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        let data = try XCTUnwrap(Data(base64Encoded: base64))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Everything sent so far. StoreKit reports the original transaction again,
    /// newly signed, when it expires or renews, so a new string isn't enough
    /// to tell a renewal.
    private var sent: [[String: Any]] { BillingServer.sent.compactMap { try? payload(of: $0) } }

    func testPurchase() async throws {
        let app = await launchWithOffer()
        XCTAssertEqual(app.purchases.offer, PlusProduct(id: productID, displayPrice: "$10.00", period: "year"))
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(app.store.user?.hasPlus, true)

        expectOnePurchaseSent()
        let bought = try XCTUnwrap(sent.first)
        XCTAssertEqual(bought["productId"] as? String, productID)
        XCTAssertEqual((bought["appAccountToken"] as? String).flatMap(UUID.init(uuidString:)), BillingServer.tokenA)
        let unfinished = await unfinishedCount()
        XCTAssertEqual(unfinished, 0)
    }

    func testRenewal() async throws {
        let app = await launchAndBuy()
        let bought = try XCTUnwrap(sent.first?["transactionId"] as? String)
        try appStore.forceRenewalOfSubscription(productIdentifier: productID)
        await eventually("the renewal has been sent", seconds: 15) {
            self.sent.contains { ($0["transactionId"] as? String).map { $0 != bought } ?? false }
        }
        XCTAssertEqual(app.store.user?.hasPlus, true)
        await expectNothingUnfinished()
    }

    /// StoreKit reports the original transaction again, now expired. The app
    /// sends it, and the server, which asks Apple, says that Plus has ended.
    func testExpiry() async throws {
        let app = await launchAndBuy()
        BillingServer.set { $0.hasPlus = false; $0.acceptingGivesPlus = false; $0.billing["appStore"] = ["status": "expired", "autoRenew": false] }
        let before = BillingServer.sent.count
        try appStore.expireSubscription(productIdentifier: productID)
        // StoreKit lists it for up to half a second longer.
        var entitlements = await StoreKitClient().currentEntitlements()
        for _ in 0..<50 where !entitlements.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
            entitlements = await StoreKitClient().currentEntitlements()
        }
        XCTAssertEqual(entitlements.count, 0, "nothing to restore")

        await eventually("the expired transaction has been sent", seconds: 15) { BillingServer.sent.count > before }
        XCTAssertEqual(sent.last?["transactionId"] as? String, sent.first?["transactionId"] as? String)
        await eventually("the account has lost Plus") { app.store.user?.hasPlus == false }
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.user?.hasPlus, false)
        XCTAssertEqual(app.store.user.flatMap(PlanSummary.init)?.canBuy, true)
    }

    func testRefund() async throws {
        let app = await launchAndBuy()
        BillingServer.set {
            $0.hasPlus = false
            $0.acceptingGivesPlus = false
            $0.billing["appStore"] = ["status": "revoked", "autoRenew": false]
        }
        let bought = try XCTUnwrap(appStore.allTransactions().first)
        try appStore.refundTransaction(identifier: bought.identifier)
        await eventually("the refund has been sent", seconds: 15) { self.sent.contains { $0["revocationDate"] != nil } }
        await eventually("the account has lost Plus") { app.store.user?.hasPlus == false }
        await expectNothingUnfinished()
    }

    func testAskToBuy() async throws {
        appStore.askToBuyEnabled = true
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.phase, .waitingForApproval)
        XCTAssertEqual(BillingServer.sent, [])

        let waiting = try XCTUnwrap(appStore.allTransactions().first)
        try appStore.approveAskToBuyTransaction(identifier: waiting.identifier)
        await eventually("the account has Plus", seconds: 15) { app.store.user?.hasPlus == true }
        await eventually("nothing is waiting") { app.purchases.phase == .idle }
        await expectNothingUnfinished()
    }

    /// Bought and finished for another Linksort account, so only the button
    /// brings it here.
    func testRestore() async throws {
        let client = StoreKitClient()
        _ = try await client.product(id: productID)
        guard case let .purchased(transaction) = try await client.purchase(productID: productID, accountToken: BillingServer.tokenB) else {
            return XCTFail("not bought")
        }
        await transaction.finish()

        let app = await launchWithOffer()
        await app.refreshOnForeground()
        XCTAssertEqual(BillingServer.sent, [])
        await app.purchases.restore()
        XCTAssertEqual(BillingServer.sent.count, 1)
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
    }

    /// StoreKit keeps what the server refused, and the next launch sends it
    /// again.
    func testARejectedTransactionStaysWithStoreKit() async throws {
        BillingServer.set { $0.transactionStatus = 400 }
        let app = await launchWithOffer()
        await app.purchases.buy()
        guard case .failed = app.purchases.phase else { return XCTFail("\(app.purchases.phase)") }
        XCTAssertEqual(app.store.user?.hasPlus, false)
        let unfinished = await unfinishedCount()
        XCTAssertEqual(unfinished, 1)

        BillingServer.set { $0.transactionStatus = 204 }
        let next = await launch()
        await eventually("the account has Plus", seconds: 15) { next.store.user?.hasPlus == true }
        await expectNothingUnfinished()
    }

    func testAPaymentMadeOfflineIsConfirmedAtTheNextLaunch() async throws {
        BillingServer.set { $0.transactionStatus = 0 }
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertTrue(app.purchases.isUnconfirmed)
        let unfinished = await unfinishedCount()
        XCTAssertEqual(unfinished, 1)

        BillingServer.set { $0.transactionStatus = 204 }
        let next = await launch()
        await eventually("the account has Plus", seconds: 15) { next.store.user?.hasPlus == true }
        await expectNothingUnfinished()
    }

    private func expectNothingUnfinished(file: StaticString = #filePath, line: UInt = #line) async {
        var count = await unfinishedCount()
        for _ in 0..<50 where count > 0 {
            try? await Task.sleep(for: .milliseconds(100))
            count = await unfinishedCount()
        }
        XCTAssertEqual(count, 0, "unfinished transactions", file: file, line: line)
    }
}
