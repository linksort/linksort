import XCTest
import LinksortKit
@testable import Linksort

/// Buying, restoring and handing over transactions, with the real `AppState`,
/// a fake server and a fake App Store. `StoreKitPurchaseTests` runs the same
/// code against StoreKit.
@MainActor
final class PlusPurchasesTests: XCTestCase {
    private let product = PlusProduct(id: "com.linksort.plus.yearly", displayPrice: "$10.00", period: "year")
    private var defaults: UserDefaults!
    private var appStore: FakeAppStore!

    override func setUp() async throws {
        BillingServer.reset()
        defaults = UserDefaults(suiteName: "PlusPurchasesTests")
        defaults.removePersistentDomain(forName: "PlusPurchasesTests")
        appStore = FakeAppStore(products: [product])
    }

    /// Signed in as A. Another call is another launch on the same device.
    private func launch() async -> AppState {
        let app = AppState(keychain: InMemoryKeychain(token: "token-a"), session: BillingServer.makeSession(), appStore: appStore, accountTokens: AppAccountTokens(defaults: defaults))
        app.purchases.retryDelays = []
        app.purchases.startListening()
        await app.bootstrap()
        XCTAssertEqual(app.session, .signedIn)
        return app
    }

    private func launchWithOffer() async -> AppState {
        let app = await launch()
        app.purchases.loadOffer()
        await eventually("the offer is there") { app.purchases.offer != nil }
        return app
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    // MARK: - On trial

    /// The features already work, which mustn't look like having bought them.
    func testBuyingOnTrial() async {
        BillingServer.set { $0.hasPlus = true; $0.billing["trialEndsAt"] = "2099-01-02T03:04:05Z" }
        let app = await launchWithOffer()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.store.user?.ownsPlus, false)

        await app.purchases.buy()
        XCTAssertEqual(app.store.user?.ownsPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["You have Linksort Plus"])
        XCTAssertEqual(app.store.user.flatMap(PlanSummary.init)?.canBuy, false)
    }

    /// "Restore purchases" must not report success because of the trial.
    func testRestoringNothingOnTrial() async {
        BillingServer.set { $0.hasPlus = true; $0.billing["trialEndsAt"] = "2099-01-02T03:04:05Z" }
        let app = await launchWithOffer()
        await app.purchases.restore()
        guard case .failed = app.purchases.phase else { return XCTFail("\(app.purchases.phase)") }
        XCTAssertEqual(app.store.user?.ownsPlus, false)
    }

    // MARK: - Apple's subscription sheet

    /// The server hears from Apple after the sheet has closed. Cancelling and
    /// taking it back are two changes, so the first one isn't the end.
    func testThePlanFollowsWhatWasChangedInApplesSheet() async {
        func set(autoRenew: Bool) {
            BillingServer.set {
                $0.hasPlus = true
                $0.billing["appStore"] = ["status": "active", "autoRenew": autoRenew]
            }
        }
        set(autoRenew: true)
        let app = await launch()
        app.purchases.planReloadDelays = [.zero, .milliseconds(300), .milliseconds(300)]
        let before = BillingServer.count("/api/users")

        app.purchases.subscriptionManaged()
        await eventually("the plan was loaded at once") { BillingServer.count("/api/users") == before + 1 }
        set(autoRenew: false)
        await eventually("the cancellation shows") { app.store.user?.billing?.appStore?.autoRenew == false }
        set(autoRenew: true)
        await eventually("taking it back shows") { app.store.user?.billing?.appStore?.autoRenew == true }
        XCTAssertEqual(BillingServer.count("/api/users"), before + 3)
        XCTAssertEqual(app.toasts.toasts, [])
    }

    func testSigningOutEndsTheReloads() async {
        let app = await launch()
        app.purchases.planReloadDelays = [.milliseconds(50)]
        let before = BillingServer.count("/api/users")
        app.purchases.subscriptionManaged()
        app.purchases.reset()
        await settle()
        XCTAssertEqual(BillingServer.count("/api/users"), before)
    }

    // MARK: - The offer

    func testTheOfferIsAskedForOncePerSession() async {
        let app = await launch()
        for _ in 1...3 { app.purchases.loadOffer() }
        await eventually("the offer is there") { app.purchases.offer == self.product }
        app.purchases.loadOffer()
        await app.refreshOnForeground()
        await settle()
        XCTAssertEqual(BillingServer.count("/api/billing/apple/start"), 1)
    }

    /// Production today: nothing about buying, and no more questions.
    func testNoOfferWhenTheServerDoesNotSell() async {
        BillingServer.set { $0.startStatus = 404 }
        let app = await launch()
        app.purchases.loadOffer()
        await eventually("the server has answered") { !app.purchases.isCheckingPlan }
        await app.refreshOnForeground()
        app.purchases.loadOffer()
        await settle()
        XCTAssertNil(app.purchases.offer)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(BillingServer.count("/api/billing/apple/start"), 1)
        XCTAssertEqual(app.toasts.toasts, [])
    }

    func testAFailedQuestionIsQuietAndAskedAgainOnReturn() async {
        BillingServer.set { $0.startStatus = 0 }
        let app = await launch()
        app.purchases.loadOffer()
        await eventually("the request has failed") { !app.purchases.isCheckingPlan }
        XCTAssertNil(app.purchases.offer)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(app.toasts.toasts, [])

        BillingServer.set { $0.startStatus = 200 }
        await app.refreshOnForeground()
        XCTAssertEqual(app.purchases.offer, product)
    }

    func testNoOfferWithoutAProduct() async {
        appStore.products = []
        let app = await launch()
        app.purchases.loadOffer()
        await eventually("the App Store has answered") { !app.purchases.isCheckingPlan }
        XCTAssertNil(app.purchases.offer)
    }

    func testAnAccountThatCannotBuyIsNotAskedAbout() async {
        BillingServer.set { $0.hasPlus = true; $0.billing["status"] = "grandfathered" }
        let app = await launch()
        app.purchases.loadOffer()
        await settle()
        XCTAssertEqual(BillingServer.count("/api/billing/apple/start"), 0)
    }

    /// 409: the plan was bought elsewhere since the user was loaded. The user
    /// is loaded again before the app says anything about the plan.
    func testAPlanBoughtElsewhereIsLoadedBeforeItIsShown() async {
        let app = await launch()
        BillingServer.set { $0.startStatus = 409; $0.hasPlus = true; $0.billing["appStore"] = ["status": "active", "autoRenew": true] }
        XCTAssertTrue(app.purchases.isCheckingPlan)
        app.purchases.loadOffer()
        await eventually("the plan is known") { !app.purchases.isCheckingPlan }
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertNil(app.purchases.offer)
        XCTAssertFalse(app.purchases.isPlanUnknown)
    }

    func testAPlanThatCannotBeLoadedIsNotShownAsFree() async {
        let app = await launch()
        BillingServer.set { $0.startStatus = 409; $0.userStatus = 500 }
        app.purchases.loadOffer()
        await eventually("the server has answered") { app.purchases.isPlanUnknown }
        BillingServer.set { $0.userStatus = 200; $0.hasPlus = true }
        await app.purchases.reloadPlan()
        XCTAssertFalse(app.purchases.isPlanUnknown)
        XCTAssertEqual(app.store.user?.hasPlus, true)
    }

    // MARK: - Buying

    func testBuyingGivesPlusAndFinishesTheTransaction() async {
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.map(\.accountToken), [BillingServer.tokenA])
        XCTAssertEqual(appStore.purchases.map(\.productID), [product.id])
        XCTAssertEqual(BillingServer.sent, ["signed-1"])
        XCTAssertEqual(appStore.finished, [1])
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["You have Linksort Plus"])
    }

    /// The server hasn't said yes yet, so StoreKit must keep the transaction.
    func testATransactionIsNotFinishedBeforeTheServerAccepts() async {
        BillingServer.set { $0.transactionDelay = 0.5 }
        let app = await launchWithOffer()
        let buying = Task { await app.purchases.buy() }
        await eventually("the transaction is on its way") { BillingServer.sent == ["signed-1"] }
        XCTAssertEqual(appStore.finished, [])
        await buying.value
        XCTAssertEqual(appStore.finished, [1])
    }

    func testCancellingSaysNothing() async {
        appStore.answer = .cancels
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(BillingServer.sent, [])
        XCTAssertEqual(app.toasts.toasts, [])
        XCTAssertNotNil(app.purchases.offer)
    }

    func testAFailedPurchaseSaysSo() async {
        appStore.answer = .fails
        let app = await launchWithOffer()
        await app.purchases.buy()
        guard case .failed = app.purchases.phase else { return XCTFail("\(app.purchases.phase)") }
        XCTAssertEqual(BillingServer.sent, [])
    }

    func testAskToBuyWaitsForTheApproval() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertTrue(app.purchases.isRequestSent)
        XCTAssertEqual(BillingServer.sent, [])
        appStore.approve()
        await eventually("the account has Plus") { app.store.user?.hasPlus == true }
        await eventually("nothing is waiting") { !app.purchases.isRequestSent }
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(appStore.finished, [1])
    }

    /// A second request could become a second subscription. Restoring stays
    /// possible and doesn't make buying possible again.
    func testNoSecondRequestIsSentWhileThePaywallIsOpen() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.count, 1)
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.count, 1)

        let synced = appStore.syncCount
        await app.purchases.restore()
        XCTAssertEqual(appStore.syncCount, synced + 1, "restoring still works")
        XCTAssertTrue(app.purchases.isRequestSent)
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.count, 1)

        app.purchases.clearRequest()
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.count, 2)
    }

    /// The note goes away with the paywall, since a declined request is never
    /// reported. Buying stays possible, and an approval still arrives.
    func testTheRequestNoteGoesAwayAndTheApprovalStillCounts() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertTrue(app.purchases.isRequestSent)
        app.purchases.clearRequest()
        XCTAssertFalse(app.purchases.isRequestSent)
        XCTAssertNotNil(app.purchases.offer)
        appStore.approve()
        await eventually("the account has Plus") { app.store.user?.hasPlus == true }
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(appStore.finished, [1])
    }

    /// Otherwise nothing says why Subscribe is disabled.
    func testTheRequestNoteStaysWhenRestoringFindsNothing() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.notice, .requestSent(error: nil))
        await app.purchases.restore()
        XCTAssertEqual(app.purchases.notice, .requestSent(error: "We didn't find a Linksort Plus subscription on this Apple Account."))
    }

    func testClosingThePaywallClearsOnlyARestoreThatFoundNothing() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        await app.purchases.restore()
        app.purchases.clearRequest()
        XCTAssertNil(app.purchases.notice)

        BillingServer.set { $0.transactionStatus = 409 }
        appStore.answer = .buys
        await app.purchases.buy()
        app.purchases.clearRequest()
        XCTAssertEqual(app.purchases.notice, .failed("Refused."), "it is about a payment")
    }

    /// A request that is still open can be approved, and billed, after the
    /// account is gone. Closing the paywall doesn't withdraw it.
    func testDeletingTheAccountWarnsOfAnOpenRequest() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        XCTAssertNil(app.purchases.deletionWarning)
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.deletionWarning, .openRequest)
        app.purchases.clearRequest()
        await app.refreshOnForeground()
        XCTAssertEqual(app.purchases.deletionWarning, .openRequest)

        // Approved: now it is a subscription, until that is cancelled.
        appStore.approve()
        await eventually("the account has Plus") { app.store.user?.hasPlus == true }
        XCTAssertEqual(app.purchases.deletionWarning, .billing)
        BillingServer.set { $0.billing["appStore"] = ["status": "active", "autoRenew": false] }
        await app.refreshOnForeground()
        XCTAssertNil(app.purchases.deletionWarning)
    }

    /// Plus from elsewhere doesn't withdraw the request either.
    func testPlusFromElsewhereKeepsTheWarningOfAnOpenRequest() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        BillingServer.set { $0.hasPlus = true; $0.billing["status"] = "active" }
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.deletionWarning, .openRequest)
    }

    /// Apple has charged for it and will again, whatever the server says.
    func testDeletingTheAccountWarnsOfARefusedPurchase() async {
        BillingServer.set { $0.transactionStatus = 409 }
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.purchases.deletionWarning, .billing)
        // The message goes away with the next attempt; the warning stays.
        appStore.answer = .cancels
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(app.purchases.deletionWarning, .billing)

        // Accepted after all, and cancelled with Apple.
        BillingServer.set {
            $0.transactionStatus = 204
            $0.acceptingGivesPlus = false
            $0.hasPlus = true
            $0.billing["appStore"] = ["status": "active", "autoRenew": false]
        }
        appStore.reportAgain(1, for: BillingServer.tokenA)
        await eventually("it is accepted") { self.appStore.finished == [1] }
        await eventually("nothing is left to warn of") { app.purchases.deletionWarning == nil }
    }

    /// Somebody else's subscription, or an old one, isn't billed to this account.
    func testDeletingTheAccountDoesNotWarnOfOtherRefusals() async {
        for (token, isCurrent) in [(BillingServer.tokenB, true), (BillingServer.tokenA, false)] {
            BillingServer.reset()
            BillingServer.set { $0.transactionStatus = 409 }
            appStore = FakeAppStore(products: [product])
            appStore.entitlements = [appStore.makeTransaction(for: token, isCurrent: isCurrent)]
            let app = await launchWithOffer()
            await app.purchases.restore()
            XCTAssertEqual(BillingServer.sent, ["signed-1"])
            XCTAssertEqual(app.purchases.phase, .failed("Refused."))
            XCTAssertNil(app.purchases.deletionWarning)
        }
    }

    /// Reported twice and refused the second time: the server has it.
    func testDeletingTheAccountDoesNotWarnOfASecondRefusal() async {
        let app = await buyReportedEarly(secondStatus: 409)
        BillingServer.set { $0.billing["appStore"] = ["status": "active", "autoRenew": false] }
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertNil(app.purchases.deletionWarning)
    }

    /// Approved and paid for, but refused by the server: that must be said even
    /// though the note is gone.
    func testARefusalAfterTheApprovalIsStillSaid() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        app.purchases.clearRequest()
        BillingServer.set { $0.transactionStatus = 409 }
        appStore.approve()
        await eventually("the refusal is said") {
            if case .failed = app.purchases.phase { return true }
            return false
        }
        XCTAssertEqual(appStore.finished, [])
    }

    /// It isn't the request that was approved.
    func testARefusedOldTransactionKeepsTheRequestNote() async {
        appStore.answer = .waits
        let app = await launchWithOffer()
        await app.purchases.buy()
        BillingServer.set { $0.transactionStatus = 409 }
        appStore.deliver(for: BillingServer.tokenA, isCurrent: false)
        await eventually("the old one is sent") { BillingServer.sent == ["signed-1"] }
        await settle()
        XCTAssertEqual(app.purchases.notice, .requestSent(error: nil))

        appStore.approve()
        await eventually("the refusal of the request is said") { app.purchases.notice == .failed("Refused.") }
    }

    /// The server is asked again right before buying: a plan bought elsewhere
    /// meanwhile must not be paid for twice.
    func testNothingIsBoughtWhenTheAccountHasAPlanByNow() async {
        let app = await launchWithOffer()
        BillingServer.set { $0.startStatus = 409; $0.hasPlus = true; $0.billing["status"] = "active" }
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.count, 0)
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertNil(app.purchases.offer)
    }

    func testNothingIsBoughtAtAPriceThatWasNotShown() async {
        let app = await launchWithOffer()
        let dearer = PlusProduct(id: product.id, displayPrice: "$12.00", period: "year")
        appStore.products = [dearer]
        await app.purchases.buy()
        XCTAssertEqual(appStore.purchases.count, 0)
        XCTAssertEqual(app.purchases.offer, dearer)
        guard case .failed = app.purchases.phase else { return XCTFail("\(app.purchases.phase)") }
    }

    func testARefusedTransactionStaysUnfinishedAndSaysWhy() async {
        BillingServer.set { $0.transactionStatus = 409; $0.message = "This subscription belongs to another Linksort account." }
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(app.purchases.phase, .failed("This subscription belongs to another Linksort account."))
        XCTAssertEqual(appStore.finished, [])
        XCTAssertFalse(app.purchases.isUnconfirmed)
        // Asking again wouldn't change the answer.
        await app.refreshOnForeground()
        XCTAssertEqual(BillingServer.sent, ["signed-1"])
    }

    // MARK: - Paid, not confirmed

    private func buyUnconfirmed(status: Int = 0) async -> AppState {
        BillingServer.set { $0.transactionStatus = status }
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertTrue(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertEqual(appStore.finished, [])
        XCTAssertEqual(app.store.user?.hasPlus, false)
        return app
    }

    func testAPaymentIsConfirmedOnReturnToTheApp() async {
        // 404: purchases were turned off in the middle of one.
        for status in [0, 500, 404] {
            BillingServer.reset()
            appStore = FakeAppStore(products: [product])
            let app = await buyUnconfirmed(status: status)
            await app.purchases.buy()
            XCTAssertEqual(appStore.purchases.count, 1, "can't be bought twice")
            BillingServer.set { $0.transactionStatus = 204 }
            await app.refreshOnForeground()
            XCTAssertEqual(app.store.user?.hasPlus, true, "\(status)")
            XCTAssertFalse(app.purchases.isUnconfirmed, "\(status)")
            XCTAssertEqual(appStore.finished, [1], "\(status)")
        }
    }

    func testAPaymentIsConfirmedAtTheNextLaunch() async {
        _ = await buyUnconfirmed()
        BillingServer.set { $0.transactionStatus = 204 }
        let next = await launch()
        await eventually("the account has Plus") { next.store.user?.hasPlus == true }
        XCTAssertEqual(appStore.finished, [1])
    }

    func testAPaymentIsConfirmedWhileTheAppStaysOpen() async {
        BillingServer.set { $0.transactionStatus = 500 }
        let app = await launchWithOffer()
        app.purchases.retryDelays = [.milliseconds(50)]
        await app.purchases.buy()
        await eventually("it was tried again") { BillingServer.sent.count >= 3 }
        BillingServer.set { $0.transactionStatus = 204 }
        await eventually("the account has Plus") { app.store.user?.hasPlus == true }
        await eventually("the payment is confirmed") { !app.purchases.isUnconfirmed }
        let count = BillingServer.sent.count
        await settle()
        XCTAssertEqual(BillingServer.sent.count, count, "and it stops")
    }

    func testTryAgainConfirmsThePayment() async {
        let app = await buyUnconfirmed()
        await app.purchases.confirm()
        XCTAssertTrue(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.purchases.phase, .idle)
        BillingServer.set { $0.transactionStatus = 204 }
        await app.purchases.confirm()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertFalse(app.purchases.isUnconfirmed)
    }

    /// Accepted, but the connection dropped before the user came back.
    func testAFailedReloadAfterwardsIsTriedAgain() async {
        let app = await launchWithOffer()
        BillingServer.set { $0.userStatus = 500 }
        await app.purchases.buy()
        XCTAssertEqual(appStore.finished, [1])
        XCTAssertTrue(app.purchases.isUnconfirmed)
        BillingServer.set { $0.userStatus = 200 }
        await app.purchases.confirm()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertFalse(app.purchases.isUnconfirmed)
    }

    // MARK: - Whose transaction it is

    func testARenewalIsHandedOver() async {
        let app = await launchWithOffer()
        await app.purchases.buy()
        appStore.deliver(for: BillingServer.tokenA)
        await eventually("the renewal is finished") { self.appStore.finished == [1, 2] }
        XCTAssertEqual(BillingServer.sent, ["signed-1", "signed-2"])
        XCTAssertEqual(app.purchases.phase, .idle)
        await settle()
        XCTAssertEqual(app.toasts.toasts.count, 1, "only about the purchase")
    }

    /// Several people can use Linksort with one Apple Account.
    func testTransactionsOfOthersAreLeftAlone() async {
        let app = await launchWithOffer()
        appStore.deliver(for: BillingServer.tokenB)
        appStore.deliver(for: nil)
        await app.refreshOnForeground()
        await settle()
        XCTAssertEqual(BillingServer.sent, [])
        XCTAssertEqual(appStore.finished, [])
    }

    /// A pays, the connection drops, and B signs in on the same device.
    func testAnUnconfirmedPaymentWaitsForItsAccount() async throws {
        let app = await buyUnconfirmed()
        app.signOut()
        BillingServer.set { $0.transactionStatus = 204 }
        try await app.signIn(email: "b@example.com", password: "secret1")
        app.purchases.loadOffer()
        await eventually("B sees the offer") { app.purchases.offer != nil }
        await app.refreshOnForeground()
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertFalse(BillingServer.state.get().log.contains { $0.transaction != nil && $0.token == "token-b" })
        XCTAssertEqual(appStore.finished, [])

        app.signOut()
        let a = await launch()
        await eventually("A has Plus") { a.store.user?.hasPlus == true }
        XCTAssertEqual(appStore.finished, [1])
    }

    /// The session ends while Apple's sheet is up.
    func testSigningOutDuringAPurchaseSendsNothing() async {
        let app = await launchWithOffer()
        appStore.duringPurchase = { app.signOut() }
        await app.purchases.buy()
        await settle()
        XCTAssertEqual(BillingServer.sent, [])
        XCTAssertEqual(appStore.finished, [])
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertNil(app.purchases.offer)
    }

    /// Returning from Apple's sheet also looks for unfinished transactions.
    func testATransactionIsSentOnceAtATime() async {
        BillingServer.set { $0.transactionDelay = 0.3 }
        let app = await launchWithOffer()
        let buying = Task { await app.purchases.buy() }
        await eventually("the transaction is on its way") { BillingServer.sent.count == 1 }
        await app.refreshOnForeground()
        await buying.value
        XCTAssertEqual(BillingServer.sent, ["signed-1"])
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["You have Linksort Plus"])
    }

    /// It expires while the purchase is on its way. The server must hear that
    /// too, and last.
    func testAChangedTransactionIsSentAfterTheOneOnItsWay() async {
        BillingServer.set { $0.transactionDelay = 0.5 }
        let app = await launchWithOffer()
        let buying = Task { await app.purchases.buy() }
        await eventually("the transaction is on its way") { BillingServer.sent == ["signed-1"] }
        appStore.reportAgain(1, for: BillingServer.tokenA, isCurrent: false)
        await settle()
        XCTAssertEqual(BillingServer.sent, ["signed-1"], "one at a time")
        await buying.value
        await eventually("the change is sent") { self.appStore.finished == [1, 1] }
        XCTAssertEqual(BillingServer.sent, ["signed-1", "signed-1-again"])
    }

    /// The app returns from Apple's sheet and asks for the user before the
    /// server has the transaction. That answer comes last.
    func testALateRefreshDoesNotTakePlusBack() async throws {
        let app = await launchWithOffer()
        BillingServer.set { $0.userDelay = 0.6 }
        let asked = BillingServer.count("/api/users")
        let late = Task { @MainActor in try await app.store.refreshUser() }
        await eventually("the refresh is on its way") { BillingServer.count("/api/users") == asked + 1 }
        BillingServer.set { $0.userDelay = 0 }
        await app.purchases.buy()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        let stale = try await late.value
        XCTAssertFalse(stale.hasPlus, "the refresh was late")
        XCTAssertEqual(app.store.user?.hasPlus, true)
    }

    /// The other way around: Plus has ended.
    func testALateRefreshDoesNotBringPlusBack() async throws {
        BillingServer.set { $0.hasPlus = true; $0.userDelay = 0 }
        let app = await launch()
        BillingServer.set { $0.userDelay = 0.6 }
        let asked = BillingServer.count("/api/users")
        let late = Task { @MainActor in try await app.store.refreshUser() }
        await eventually("the refresh is on its way") { BillingServer.count("/api/users") == asked + 1 }
        BillingServer.set { $0.userDelay = 0; $0.hasPlus = false }
        await app.refreshOnForeground()
        let stale = try await late.value
        XCTAssertTrue(stale.hasPlus, "the refresh was late")
        XCTAssertEqual(app.store.user?.hasPlus, false)
    }

    /// While Apple's sheet is up, an old transaction is accepted and changes
    /// nothing. The refresh after it is answered between the purchase being
    /// accepted and the refresh that shows Plus.
    func testAPurchaseIsNotMissedByAnEarlierRefresh() async {
        let app = await launchWithOffer()
        BillingServer.set { $0.acceptingGivesPlus = false; $0.userDelay = 0.6 }
        let asked = BillingServer.count("/api/users")
        appStore.duringPurchase = {
            self.appStore.deliver(for: BillingServer.tokenA)
            await self.eventually("the first refresh is on its way") { BillingServer.count("/api/users") == asked + 1 }
            BillingServer.set { $0.acceptingGivesPlus = true; $0.transactionDelay = 0.3 }
        }
        await app.purchases.buy()
        XCTAssertEqual(BillingServer.sent, ["signed-1", "signed-2"])
        XCTAssertEqual(BillingServer.count("/api/users"), asked + 2)
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["You have Linksort Plus"])
    }

    /// Each test is a new app in the same process.
    func testListeningEndsWithTheApp() async {
        var app: AppState? = await launch()
        XCTAssertFalse(appStore.updatesEnded.get())
        weak var purchases = app?.purchases
        app = nil
        await eventually("the app is gone") { purchases == nil }
        await eventually("nobody listens") { self.appStore.updatesEnded.get() }
    }

    // MARK: - Old transactions

    /// StoreKit reports an expired one while the user can't be loaded. That is
    /// tried again, but nobody has just paid, and Plus can still be bought.
    func testAnExpiredTransactionIsNotCalledAPayment() async {
        let app = await launchWithOffer()
        app.purchases.retryDelays = [.milliseconds(50)]
        BillingServer.set { $0.acceptingGivesPlus = false; $0.userStatus = 500 }
        let asked = BillingServer.count("/api/users")
        appStore.deliver(for: BillingServer.tokenA, isCurrent: false)
        await eventually("the user is asked for again") { BillingServer.count("/api/users") >= asked + 3 }
        XCTAssertEqual(appStore.finished, [1])
        XCTAssertFalse(app.purchases.isUnconfirmed)

        BillingServer.set { $0.acceptingGivesPlus = true; $0.userStatus = 200 }
        await app.purchases.buy()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertFalse(app.purchases.isUnconfirmed)
    }

    /// The server can't be reached: only a current transaction is a payment.
    func testOnlyACurrentTransactionWaitsForConfirmation() async {
        for isCurrent in [false, true] {
            BillingServer.reset()
            appStore = FakeAppStore(products: [product])
            let app = await launchWithOffer()
            BillingServer.set { $0.transactionStatus = 0 }
            appStore.deliver(for: BillingServer.tokenA, isCurrent: isCurrent)
            await eventually("it is sent") { BillingServer.sent.count == 1 }
            if isCurrent { await eventually("it is unconfirmed") { app.purchases.isUnconfirmed } }
            await settle()
            XCTAssertEqual(app.purchases.isUnconfirmed, isCurrent)
            XCTAssertEqual(appStore.finished, [])
            // Sent again on return either way.
            BillingServer.set { $0.transactionStatus = 204 }
            await app.refreshOnForeground()
            XCTAssertEqual(appStore.finished, [1])
            XCTAssertFalse(app.purchases.isUnconfirmed)
        }
    }

    /// A subscription in its grace period can be restored although its
    /// transaction has expired. A tap always gets an answer.
    func testRestoringAnExpiredTransactionWithoutTheUserSaysSo() async {
        appStore.entitlements = [appStore.makeTransaction(for: BillingServer.tokenA, isCurrent: false)]
        let app = await launchWithOffer()
        BillingServer.set { $0.userStatus = 500 }
        await app.purchases.restore()
        XCTAssertEqual(app.purchases.phase, .failed("We couldn't reach Linksort. Please try again."))
        BillingServer.set { $0.userStatus = 200 }
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
    }

    // MARK: - Reported again

    /// StoreKit reports the original purchase again when it has expired. It is
    /// sent again, and nothing is said about it.
    func testAChangedTransactionIsSentAgainQuietly() async {
        let app = await launchWithOffer()
        await app.purchases.buy()
        BillingServer.set { $0.hasPlus = false; $0.acceptingGivesPlus = false }
        appStore.reportAgain(1, for: BillingServer.tokenA)
        await eventually("the account has lost Plus") { app.store.user?.hasPlus == false }
        XCTAssertEqual(BillingServer.sent, ["signed-1", "signed-1-again"])
        XCTAssertEqual(appStore.finished, [1, 1])
        await settle()
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.toasts.toasts.count, 1, "only about the purchase")
    }

    /// The second report is on its way before the app shows Plus, and is
    /// accepted after.
    func testPlusIsAnnouncedOnce() async {
        let app = await launchWithOffer()
        BillingServer.set { $0.userDelay = 0.3 }
        let asked = BillingServer.count("/api/users")
        let buying = Task { await app.purchases.buy() }
        await eventually("the user is asked for") { BillingServer.count("/api/users") == asked + 1 }
        BillingServer.set { $0.transactionDelay = 0.6 }
        appStore.reportAgain(1, for: BillingServer.tokenA)
        await buying.value
        XCTAssertEqual(BillingServer.sent, ["signed-1", "signed-1-again"])
        XCTAssertEqual(app.toasts.toasts.count, 1)
        await eventually("the user is asked for again") { BillingServer.count("/api/users") == asked + 2 }
        await eventually("that is answered") { !app.purchases.isUnconfirmed }
        await settle()
        XCTAssertEqual(app.toasts.toasts.map(\.title), ["You have Linksort Plus"])
    }

    /// StoreKit reports the purchase, and the server accepts it, before the
    /// purchase itself returns. Then it is sent a second time.
    private func buyReportedEarly(secondStatus: Int, userStatus: Int = 200) async -> AppState {
        let app = await launchWithOffer()
        let asked = BillingServer.count("/api/users")
        appStore.duringPurchase = {
            BillingServer.set { $0.userStatus = userStatus }
            self.appStore.reportAgain(1, for: BillingServer.tokenA)
            await self.eventually("the report is dealt with") { BillingServer.count("/api/users") > asked }
            BillingServer.set { $0.transactionStatus = secondStatus }
        }
        await app.purchases.buy()
        await settle()
        XCTAssertEqual(BillingServer.sent, ["signed-1-again", "signed-1"], "\(secondStatus)")
        return app
    }

    /// Whatever comes of the second time, the account has Plus.
    func testAPurchaseReportedBeforeItReturns() async {
        for status in [204, 409, 400, 500, 0] {
            BillingServer.reset()
            defaults.removePersistentDomain(forName: "PlusPurchasesTests")
            appStore = FakeAppStore(products: [product])
            let app = await buyReportedEarly(secondStatus: status)
            XCTAssertEqual(app.store.user?.hasPlus, true, "\(status)")
            XCTAssertEqual(app.purchases.phase, .idle, "\(status)")
            XCTAssertEqual(app.toasts.toasts.filter { $0.title == "You have Linksort Plus" }.count, 1, "\(status)")
            // StoreKit has nothing left to confirm.
            await app.refreshOnForeground()
            XCTAssertFalse(app.purchases.isUnconfirmed, "\(status)")
            XCTAssertEqual(BillingServer.sent.count, 2, "\(status)")
        }
    }

    /// The same, while the user can't be loaded. `PurchaseNotice` says that the
    /// payment went through for as long as `isUnconfirmed`, not the refusal.
    func testASecondRefusalDoesNotHideAnAcceptedPurchase() async {
        let app = await buyReportedEarly(secondStatus: 409, userStatus: 500)
        XCTAssertEqual(app.store.user?.hasPlus, false)
        XCTAssertTrue(app.purchases.isUnconfirmed)

        BillingServer.set { $0.userStatus = 200 }
        await app.refreshOnForeground()
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.toasts.toasts.filter { $0.title == "You have Linksort Plus" }.count, 1)
    }

    /// Never accepted, so once it is refused nothing is left to confirm.
    func testARefusalEndsTheWaitForAPaymentThatWasNeverAccepted() async {
        BillingServer.set { $0.transactionStatus = 500 }
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertTrue(app.purchases.isUnconfirmed)

        BillingServer.set { $0.transactionStatus = 409 }
        await app.refreshOnForeground()
        XCTAssertFalse(app.purchases.isUnconfirmed)
        XCTAssertEqual(app.purchases.phase, .failed("Refused."))
        XCTAssertEqual(appStore.finished, [])
    }

    /// Refused, and then changed: the server is asked once more.
    func testARefusedTransactionIsSentAgainWhenItChanges() async {
        BillingServer.set { $0.transactionStatus = 409 }
        let app = await launchWithOffer()
        await app.purchases.buy()
        XCTAssertEqual(appStore.finished, [])
        BillingServer.set { $0.transactionStatus = 204 }
        appStore.reportAgain(1, for: BillingServer.tokenA)
        await eventually("the account has Plus") { app.store.user?.hasPlus == true }
        XCTAssertEqual(BillingServer.sent, ["signed-1", "signed-1-again"])
        XCTAssertEqual(appStore.finished, [1])
        await eventually("nothing is wrong anymore") { app.purchases.phase == .idle }
    }

    // MARK: - Restoring

    func testRestoring() async {
        appStore.entitlements = [appStore.makeTransaction(for: BillingServer.tokenB)]
        let app = await launchWithOffer()
        await app.purchases.restore()
        XCTAssertEqual(appStore.syncCount, 0, "no password needed")
        XCTAssertEqual(BillingServer.sent, ["signed-1"])
        XCTAssertEqual(app.store.user?.hasPlus, true)
        XCTAssertEqual(app.purchases.phase, .idle)
    }

    func testRestoringAsksTheAppStoreWhenTheDeviceKnowsNothing() async {
        appStore.entitlementsAfterSync = [appStore.makeTransaction(for: nil)]
        let app = await launchWithOffer()
        await app.purchases.restore()
        XCTAssertEqual(appStore.syncCount, 1)
        XCTAssertEqual(app.store.user?.hasPlus, true)
    }

    func testRestoringWithNothingToRestore() async {
        let app = await launchWithOffer()
        await app.purchases.restore()
        XCTAssertEqual(app.purchases.phase, .failed("We didn't find a Linksort Plus subscription on this Apple Account."))
    }

    func testRestoringSomebodyElsesSubscription() async {
        BillingServer.set { $0.transactionStatus = 409; $0.message = "This subscription belongs to another Linksort account." }
        appStore.entitlements = [appStore.makeTransaction(for: BillingServer.tokenB)]
        let app = await launchWithOffer()
        await app.purchases.restore()
        XCTAssertEqual(app.purchases.phase, .failed("This subscription belongs to another Linksort account."))
        XCTAssertEqual(app.store.user?.hasPlus, false)
    }

    /// Not a payment that went through just now, so it doesn't say so.
    func testRestoringOffline() async {
        BillingServer.set { $0.transactionStatus = 0 }
        appStore.entitlements = [appStore.makeTransaction(for: BillingServer.tokenB)]
        let app = await launchWithOffer()
        await app.purchases.restore()
        XCTAssertEqual(app.purchases.phase, .failed("We couldn't reach Linksort. Please try again."))
        XCTAssertFalse(app.purchases.isUnconfirmed)
    }
}

/// What Account says about each plan.
final class PlanSummaryTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private var day: String { date.formatted(date: .long, time: .omitted) }

    private func plan(_ billing: Billing?, plus: Bool) -> PlanSummary? {
        PlanSummary(user: User(id: "a", email: "", firstName: "", token: "", features: plus ? .all : .none, billing: billing))
    }

    private func apple(_ status: AppStoreBilling.Status, renews: Bool = false) -> AppStoreBilling {
        AppStoreBilling(status: status, autoRenew: renews, expiresAt: date)
    }

    private struct Expected {
        var name = "Linksort Plus"
        var badge: String?
        var says: [String]
        var manages = false
        var canBuy = false
    }

    func testEveryState() throws {
        let states: [(String, Billing, plus: Bool, Expected)] = [
            ("free", Billing(), false, Expected(name: "Free", badge: nil, says: ["save"], canBuy: true)),
            ("trial", Billing(trialEndsAt: date), true, Expected(badge: "Trial", says: ["trial ends on \(day)", "existing tags stay"], canBuy: true)),
            ("trial, web over", Billing(status: .canceled, trialEndsAt: date), true, Expected(badge: "Trial", says: ["trial ends on \(day)"], canBuy: true)),
            ("trial, apple refunded", Billing(trialEndsAt: date, appStore: apple(.revoked)), true, Expected(badge: "Trial", says: ["trial ends on \(day)"], canBuy: true)),
            ("early", Billing(status: .grandfathered), true, Expected(badge: "Free for early members", says: ["free for you"])),
            ("web", Billing(status: .active, currentPeriodEnd: date), true, Expected(badge: "Active", says: ["Renews on \(day)", "linksort.com"])),
            ("web ending", Billing(status: .active, currentPeriodEnd: date, cancelAtPeriodEnd: true), true, Expected(badge: "Ends soon", says: ["Ends on \(day)"])),
            ("web late", Billing(status: .pastDue), true, Expected(badge: "Payment issue", says: ["didn't go through."])),
            ("web late, paused", Billing(status: .pastDue), false, Expected(badge: "Payment issue", says: ["paused"])),
            ("web over", Billing(status: .canceled), false, Expected(name: "Free", badge: nil, says: ["save"], canBuy: true)),
            ("apple", Billing(appStore: apple(.active, renews: true)), true, Expected(badge: "Active", says: ["App Store", "Renews on \(day)"], manages: true)),
            ("apple cancelled", Billing(appStore: apple(.active)), true, Expected(badge: "Ends soon", says: ["Ends on \(day)"], manages: true)),
            ("apple grace", Billing(appStore: apple(.gracePeriod, renews: true)), true, Expected(badge: "Payment issue", says: ["You keep Linksort Plus"], manages: true)),
            ("apple retry", Billing(appStore: apple(.billingRetry, renews: true)), false, Expected(badge: "Payment issue", says: ["paused"], manages: true)),
            ("apple expired", Billing(appStore: apple(.expired)), false, Expected(name: "Free", badge: nil, says: ["ended on \(day)"], canBuy: true)),
            ("apple refunded", Billing(appStore: apple(.revoked)), false, Expected(name: "Free", badge: nil, says: ["refunded"], canBuy: true)),
            ("both", Billing(status: .active, appStore: apple(.active, renews: true)), true, Expected(badge: "Active", says: ["linksort.com", "pay for both"], manages: true)),
            ("early and apple", Billing(status: .grandfathered, appStore: apple(.active, renews: true)), true, Expected(badge: "Free for early members", says: ["don't need it"], manages: true)),
        ]
        for (name, billing, plus, expected) in states {
            let plan = try XCTUnwrap(plan(billing, plus: plus), name)
            XCTAssertEqual(plan.name, expected.name, name)
            XCTAssertEqual(plan.badge?.text, expected.badge, name)
            let text = plan.text + " " + (plan.appStoreNote ?? "")
            for words in expected.says { XCTAssertTrue(text.contains(words), "\(name): \(text)") }
            XCTAssertEqual(plan.canManageInAppStore, expected.manages, name)
            XCTAssertEqual(plan.canBuy, expected.canBuy, name)
            for character in ["!", "\u{2014}", "  "] { XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).contains(character), "\(name): \(text)") }
        }
    }

    /// The last paid period is over by then, so its date would mislead.
    func testTheGracePeriodHasNoDate() {
        XCTAssertEqual(plan(Billing(appStore: apple(.gracePeriod, renews: true)), plus: true)?.text.contains(day), false)
    }

    func testNoPlanWithoutBilling() {
        XCTAssertNil(plan(nil, plus: true))
        XCTAssertNil(plan(Billing(enabled: false), plus: true))
    }
}
