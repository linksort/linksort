import XCTest

/// Buying Linksort Plus with `MockServer` and `FakeAppStore`. Apple's own
/// sheets never open here. Without `-MockAppStore` the server doesn't sell,
/// as in production today.
@MainActor
final class PlusPurchaseUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func launch(_ route: String, _ arguments: String..., free: Bool = true, sells: Bool = true) {
        app.launchArguments = ["-UITestMock", "-MockSignedIn", "-MockRoute", route] + arguments
        if free { app.launchArguments.append("-MockFreePlan") }
        if sells { app.launchArguments.append("-MockAppStore") }
        app.launch()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private var paywall: XCUIElement { app.descendants(matching: .any)["paywall"] }
    private var openPaywall: XCUIElement { app.buttons["open-paywall"].firstMatch }
    private var planName: XCUIElement { app.staticTexts["plan-name"] }
    private var planText: XCUIElement { app.staticTexts["plan-text"] }

    private func tapWhenReady(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15), file: file, line: line)
        for _ in 1...5 where !element.isHittable { app.swipeUp() }
        element.tap()
    }

    private func openThePaywall(file: StaticString = #filePath, line: UInt = #line) {
        tapWhenReady(openPaywall, file: file, line: line)
        XCTAssertTrue(app.staticTexts["paywall-price"].waitForExistence(timeout: 10), file: file, line: line)
    }

    private func subscribe() { tapWhenReady(app.buttons["paywall-subscribe"]) }

    private func expectPlus(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 15), "the paywall closes", file: file, line: line)
        let plus = NSPredicate(format: "label == %@", "Linksort Plus")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: plus, evaluatedWith: planName)], timeout: 10), .completed, file: file, line: line)
        XCTAssertFalse(app.buttons["open-paywall"].exists, file: file, line: line)
    }

    /// The paywall says so and is closed by hand.
    private func closeAfterBuying(file: StaticString = #filePath, line: UInt = #line) {
        let done = app.buttons["paywall-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 15), "the paywall says that it's bought", file: file, line: line)
        XCTAssertFalse(app.buttons["paywall-subscribe"].exists, "can't be bought twice", file: file, line: line)
        done.tap()
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 15), "the paywall closes", file: file, line: line)
    }

    private func leaveAndReturn() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
    }

    // MARK: - The server doesn't sell

    func testNothingAboutBuyingWhenTheServerDoesNotSell() throws {
        for route in ["account", "detail?id=l2"] {
            launch(route, sells: false)
            let content = route == "account" ? planName : app.descendants(matching: .any)["plus-prompt"]
            XCTAssertTrue(content.waitForExistence(timeout: 15), route)
            let words = ["upgrade", "subscribe", "subscription", "price", "buy", "purchase", "billing", "$", "Get Linksort Plus"]
            let format = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " OR ")
            let offenders = app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: words))
            XCTAssertEqual(offenders.count, 0, "\(route): \(offenders.allElementsBoundByIndex.map(\.label))")
            attach("not-for-sale-\(route.prefix(6))")
        }
    }

    // MARK: - Buying

    func testBuyingInAccount() throws {
        launch("account")
        XCTAssertTrue(planName.waitForExistence(timeout: 15))
        XCTAssertEqual(planName.label, "Free")
        XCTAssertTrue(openPaywall.waitForExistence(timeout: 10))
        attach("account-free")
        openThePaywall()
        XCTAssertEqual(app.staticTexts["paywall-price"].label, "$10.00 per year")
        XCTAssertEqual(app.staticTexts["paywall-renewal"].label, "Renews every year until you cancel.")
        XCTAssertTrue(app.buttons["paywall-subscribe"].isHittable)
        XCTAssertTrue(paywall.buttons["restore-purchases"].isHittable)
        // Not in `links`: SwiftUI reports its Link view as another type.
        for link in ["Terms of service", "Privacy policy"] {
            XCTAssertTrue(paywall.descendants(matching: .any)[link].firstMatch.isHittable, link)
        }
        XCTAssertFalse(paywall.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "linksort.com")).firstMatch.exists)
        attach("paywall")
        subscribe()
        closeAfterBuying()
        expectPlus()
        XCTAssertTrue(app.buttons["manage-subscription"].exists)
        attach("account-plus")
    }

    /// On trial the AI features already work, and Plus can still be bought.
    func testBuyingOnTrial() throws {
        launch("account", "-MockBilling", #"{"enabled":true,"status":"none","trialEndsAt":"2099-01-05T12:00:00Z"}"#, free: false)
        XCTAssertTrue(planText.waitForExistence(timeout: 15))
        XCTAssertTrue(planText.label.contains("trial ends on"), planText.label)
        XCTAssertTrue(openPaywall.waitForExistence(timeout: 10))
        attach("account-trial")
        openThePaywall()
        XCTAssertTrue(app.staticTexts["paywall-trial"].exists)
        attach("paywall-trial")
        subscribe()
        closeAfterBuying()
        expectPlus()
        attach("account-after-trial")
    }

    func testBuyingFromALinkPage() throws {
        launch("detail?id=l2")
        openThePaywall()
        attach("paywall-over-link")
        subscribe()
        closeAfterBuying()
        XCTAssertTrue(app.descendants(matching: .any)["plus-prompt"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["summary-card"].waitForExistence(timeout: 15))
    }

    func testBuyingFromTheChat() throws {
        launch("chat?send=hello")
        openThePaywall()
        subscribe()
        closeAfterBuying()
        XCTAssertTrue(app.descendants(matching: .any)["plus-prompt"].waitForNonExistence(timeout: 10))
        attach("chat-after-buying")
    }

    /// Paying isn't agreeing to the AI services.
    func testTheAIQuestionFollowsThePurchase() throws {
        launch("account", "-MockAIUnanswered")
        openThePaywall()
        subscribe()
        closeAfterBuying()
        XCTAssertTrue(app.buttons["ai-consent-allow"].waitForExistence(timeout: 20))
        attach("ai-consent-after-buying")
    }

    /// Apple's "You're all set" covers the paywall when Plus turns on.
    func testThePaywallClosesAfterApplesAlert() throws {
        for route in ["account", "detail?id=l2", "chat?send=hello"] {
            launch(route, "-MockPurchaseAlert")
            openThePaywall()
            subscribe()
            let alert = app.alerts["You're all set"]
            XCTAssertTrue(alert.waitForExistence(timeout: 15), route)
            XCTAssertTrue(app.buttons["paywall-done"].waitForExistence(timeout: 15), route)
            attach("alert-over-paywall-\(route.prefix(6))")
            alert.buttons["OK"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 10), route)
            attach("paywall-bought-\(route.prefix(6))")
            closeAfterBuying()
            // On a real iPhone it came back.
            XCTAssertFalse(paywall.waitForExistence(timeout: 3), route)
        }
    }

    func testClosingThePaywall() throws {
        launch("account")
        openThePaywall()
        app.buttons["paywall-close"].tap()
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 10))
        XCTAssertEqual(planName.label, "Free")
    }

    func testCancellingKeepsThePaywallOpen() throws {
        launch("account", "-MockPurchase", "cancels")
        openThePaywall()
        subscribe()
        XCTAssertTrue(app.buttons["paywall-subscribe"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["purchase-error"].exists)
    }

    func testAFailedPurchase() throws {
        launch("account", "-MockPurchase", "fails")
        openThePaywall()
        subscribe()
        XCTAssertTrue(app.staticTexts["purchase-error"].firstMatch.waitForExistence(timeout: 10))
        attach("paywall-failed")
    }

    func testARequestToBuyIsSaidOnce() throws {
        launch("account", "-MockPurchase", "waits")
        openThePaywall()
        subscribe()
        XCTAssertTrue(app.staticTexts["purchase-requested"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["paywall-subscribe"].isEnabled, "no second request")
        XCTAssertTrue(paywall.buttons["restore-purchases"].isEnabled)
        attach("paywall-requested")
        app.buttons["paywall-close"].tap()
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 10))
        XCTAssertTrue(openPaywall.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["purchase-requested"].exists, "Account doesn't say so")
        openThePaywall()
        XCTAssertFalse(app.staticTexts["purchase-requested"].exists, "said once")
        XCTAssertTrue(app.buttons["paywall-subscribe"].isEnabled)
        app.buttons["paywall-close"].tap()
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 10))

        tapWhenReady(app.buttons["Delete account"])
        let alert = app.alerts["Apple may still bill you"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertFalse(alert.buttons["Manage subscription"].exists, "there is none yet")
        XCTAssertTrue(alert.buttons["Delete anyway"].exists)
        attach("delete-open-request")
    }

    func testAPaymentIsConfirmedOnReturn() throws {
        launch("account", "-MockConfirmFails")
        openThePaywall()
        subscribe()
        XCTAssertTrue(app.staticTexts["purchase-unconfirmed"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["paywall-subscribe"].exists, "can't be bought twice")
        attach("paywall-unconfirmed")
        app.buttons["paywall-close"].tap()
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["purchase-unconfirmed"].exists)
        attach("account-unconfirmed")
        leaveAndReturn()
        expectPlus()
    }

    func testARefusedPurchaseSaysWhy() throws {
        launch("account", "-MockConfirmRefused")
        openThePaywall()
        subscribe()
        let error = app.staticTexts["purchase-error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertTrue(error.label.contains("another Linksort account"), error.label)
        attach("paywall-refused")
    }

    /// At the largest text size a message must not cost the buttons and links
    /// their room: they keep the size they had without it. (A label that is cut
    /// off still reads in full here, so the size is what tells.)
    func testMessagesFitAtTheLargestTextSize() throws {
        let states = [(message: "purchase-requested", arguments: ["-MockPurchase", "waits"]), (message: "purchase-unconfirmed", arguments: ["-MockConfirmFails"])]
        for state in states {
            app.launchArguments = ["-UITestMock", "-MockSignedIn", "-MockRoute", "account", "-MockFreePlan", "-MockAppStore", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] + state.arguments
            app.launch()
            openThePaywall()
            let sells = state.message == "purchase-requested"
            var controls = ["Terms of service", "Privacy policy"].map { paywall.descendants(matching: .any)[$0].firstMatch }
            if sells { controls = [app.buttons["paywall-subscribe"], paywall.buttons["restore-purchases"]] + controls }
            let sizes = controls.map(\.frame.size)
            subscribe()

            let message = paywall.staticTexts[state.message]
            XCTAssertTrue(message.waitForExistence(timeout: 10), state.message)
            let inView = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: message)
            XCTAssertEqual(XCTWaiter().wait(for: [inView], timeout: 5), .completed, "\(state.message) is scrolled into view")
            attach("largest-text-\(state.message)")
            if !sells {
                let tryAgain = paywall.buttons["purchase-confirm"]
                XCTAssertGreaterThan(tryAgain.frame.height, 44, "Try again")
                for _ in 1...5 where !tryAgain.isHittable { app.swipeUp() }
                XCTAssertTrue(tryAgain.isHittable, "Try again")
            }
            for (control, size) in zip(controls, sizes) {
                let what = "\(state.message): \(control.label)"
                XCTAssertEqual(control.frame.width, size.width, accuracy: 1, what)
                XCTAssertEqual(control.frame.height, size.height, accuracy: 1, what)
                for _ in 1...5 where !control.isHittable { app.swipeUp() }
                XCTAssertTrue(control.isHittable, what)
            }
            attach("largest-text-\(state.message)-end")
        }
    }

    func testRestoring() throws {
        launch("account", "-MockHasEntitlement")
        tapWhenReady(app.buttons["restore-purchases"].firstMatch)
        expectPlus()
    }

    func testRestoringNothing() throws {
        launch("account")
        tapWhenReady(app.buttons["restore-purchases"].firstMatch)
        XCTAssertTrue(app.staticTexts["purchase-error"].firstMatch.waitForExistence(timeout: 10))
        attach("account-nothing-to-restore")
    }

    /// The first thing Account says is right, never "Free" first.
    func testAPlanBoughtElsewhere() throws {
        launch("account", "-MockPlanElsewhere")
        XCTAssertTrue(planName.waitForExistence(timeout: 15))
        XCTAssertEqual(planName.label, "Linksort Plus")
        XCTAssertFalse(app.buttons["open-paywall"].exists)
    }

    // MARK: - Plan states

    func testAccountDescribesEveryPlan() throws {
        let date = "2027-06-15T12:00:00Z"
        func apple(_ status: String, renews: Bool) -> String {
            #""appStore":{"status":"\#(status)","autoRenew":\#(renews),"expiresAt":"\#(date)"}"#
        }
        let states: [(name: String, billing: String, free: Bool, says: String, manages: Bool)] = [
            ("early", #""status":"grandfathered""#, false, "free for you", false),
            ("web", #""status":"active","currentPeriodEnd":"\#(date)""#, false, "2027", false),
            ("apple-cancelled", #""status":"none",\#(apple("active", renews: false))"#, false, "Ends on", true),
            ("apple-grace", #""status":"none",\#(apple("grace_period", renews: true))"#, false, "You keep Linksort Plus", true),
            ("apple-retry", #""status":"none",\#(apple("billing_retry", renews: true))"#, true, "AI features are paused", true),
            ("apple-expired", #""status":"none",\#(apple("expired", renews: false))"#, true, "ended on", false),
            ("both", #""status":"active","currentPeriodEnd":"\#(date)",\#(apple("active", renews: true))"#, false, "linksort.com", true),
        ]
        for state in states {
            launch("account", "-MockBilling", "{\"enabled\":true,\(state.billing)}", free: state.free)
            XCTAssertTrue(planText.waitForExistence(timeout: 15), state.name)
            XCTAssertTrue(planText.label.contains(state.says), "\(state.name): \(planText.label)")
            XCTAssertEqual(app.buttons["manage-subscription"].exists, state.manages, state.name)
            XCTAssertEqual(app.staticTexts["plan-app-store-note"].exists, state.name == "both", state.name)
            if state.name == "apple-expired" {
                XCTAssertTrue(openPaywall.waitForExistence(timeout: 10), "can subscribe again")
            } else {
                XCTAssertFalse(app.buttons["open-paywall"].exists, state.name)
            }
            attach("plan-\(state.name)")
        }
    }

    // MARK: - Deleting the account

    func testDeletingWarnsThatAppleKeepsBilling() throws {
        launch("account", "-MockBilling", #"{"enabled":true,"status":"none","appStore":{"status":"active","autoRenew":true,"expiresAt":"2027-06-15T12:00:00Z"}}"#, free: false)
        tapWhenReady(app.buttons["Delete account"])
        let alert = app.alerts["Apple will keep billing you"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["Manage subscription"].exists)
        attach("delete-warning")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))

        tapWhenReady(app.buttons["Delete account"])
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Delete anyway"].tap()
        XCTAssertTrue(app.textFields["signin-email"].waitForExistence(timeout: 15))
    }

    /// Apple charges nothing more once the subscription is cancelled.
    func testDeletingWithoutARenewalAsksTheUsualQuestion() throws {
        launch("account", "-MockBilling", #"{"enabled":true,"status":"none","appStore":{"status":"active","autoRenew":false,"expiresAt":"2027-06-15T12:00:00Z"}}"#, free: false)
        tapWhenReady(app.buttons["Delete account"])
        let alert = app.alerts["Are you sure you want to delete your account?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Yes, Delete"].tap()
        XCTAssertTrue(app.textFields["signin-email"].waitForExistence(timeout: 15))
    }
}
