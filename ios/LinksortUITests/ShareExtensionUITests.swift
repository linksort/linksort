import XCTest

/// End-to-end check that the Share Extension follows the app's session.
///
/// Runs the *real* app (real Keychain, real `APIClient`) against
/// `FakeLinksortServer`, hosted in this test runner and reached by the app and
/// the extension alike through the `-BaseURLOverride` launch argument (DEBUG
/// only; it persists the origin in the shared app-group defaults). Safari is
/// driven to share a page from the fake server to Linksort three times:
/// signed in as A, signed out, and signed in as B. The server records which
/// bearer token each save used, which is the assertion that matters. A second
/// test does the same for the plans: a free account is turned away at sign-in
/// and an account that loses Plus is signed out, and each time the share sheet
/// must ask for a sign-in and save nothing.
///
/// Opt in with
/// `TEST_RUNNER_SHARE_E2E=1 xcodebuild … test -only-testing:LinksortUITests/ShareExtensionUITests`
/// — it drives Safari and the system share sheet (slower and more
/// iOS-version-dependent than the mocked suite; written against iOS 26) and it
/// uses the simulator's real Keychain and shared defaults (restored at the end).
@MainActor
final class ShareExtensionUITests: XCTestCase {
    private var app: XCUIApplication!
    private var safari: XCUIApplication!
    private var springboard: XCUIApplication!
    private var server: FakeLinksortServer!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SHARE_E2E"] == "1", "Set TEST_RUNNER_SHARE_E2E=1 to run the share-sheet end-to-end test.")
        continueAfterFailure = false
        server = try FakeLinksortServer()
        try server.start()
        app = XCUIApplication()
        app.launchArguments = ["-BaseURLOverride", server.baseURL.absoluteString]
        safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }

    override func tearDown() async throws {
        // Leave the simulator as we found it: signed out, production origin.
        if let app, let server {
            app.activate()
            signOutIfSignedIn()
            app.terminate()
            app.launchArguments = ["-BaseURLOverride", ""]
            app.launch()
            app.terminate()
            server.stop()
        }
        safari?.terminate()
    }

    // MARK: - App helpers

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func signIn(as email: String) {
        submitSignIn(as: email)
        XCTAssertTrue(app.staticTexts["header-title"].waitForExistence(timeout: 20), "expected the home screen after signing in")
    }

    private func submitSignIn(as email: String) {
        let field = app.textFields["signin-email"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), "expected the sign-in screen")
        // The form keeps what was typed when an account is turned away. Tap at
        // the field's trailing end so the caret is after it, then delete it.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        if let existing = field.value as? String, !existing.isEmpty, existing != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        field.typeText(email)
        let password = app.secureTextFields["signin-password"]
        password.tap()
        password.typeText("anything")
        app.buttons["signin-submit"].tap()
    }

    private func expectTurnedAway(_ what: String) {
        let notice = app.staticTexts["signed-out-reason"]
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "expected the Plus notice on the sign-in screen: \(what)")
        XCTAssertEqual(notice.label, "This app is for Linksort Plus members. This account doesn't have Linksort Plus.")
        XCTAssertTrue(app.textFields["signin-email"].exists)
        XCTAssertFalse(app.staticTexts["header-title"].exists, "the app must not show: \(what)")
    }

    private func signOutIfSignedIn() {
        let menu = app.buttons["user-menu"]
        guard menu.waitForExistence(timeout: 10) else { return }
        let signOut = app.buttons["Sign out"]
        // The menu can be slow to open right after the app comes back to the foreground.
        for _ in 1...3 where !signOut.exists {
            menu.tap()
            _ = signOut.waitForExistence(timeout: 8)
        }
        XCTAssertTrue(signOut.exists, "the user menu did not open")
        signOut.tap()
        XCTAssertTrue(app.textFields["signin-email"].waitForExistence(timeout: 10), "expected the sign-in screen after signing out")
    }

    // MARK: - Share-sheet helpers

    /// The share sheet and the extension's card are remote views; they surface
    /// under Safari (and sometimes SpringBoard). Queries against them are slow
    /// (seconds), so the test leans on the server wherever it can.
    private var hosts: [XCUIApplication] { [safari, springboard] }

    private func element(_ types: [XCUIElement.ElementType], _ name: String) -> XCUIElement? {
        for host in hosts {
            for type in types {
                let byId = host.descendants(matching: type).matching(identifier: name).firstMatch
                if byId.exists { return byId }
                let byLabel = host.descendants(matching: type).matching(NSPredicate(format: "label == %@", name)).firstMatch
                if byLabel.exists { return byLabel }
            }
        }
        return nil
    }

    private func waitFor(_ types: [XCUIElement.ElementType], _ name: String, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let e = element(types, name) { return e }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        return nil
    }

    /// The share sheet's Linksort cell: sometimes labelled itself, sometimes only
    /// through its `cellTitleLabel` child.
    private func linksortShareCell() -> XCUIElement? {
        for host in hosts {
            let byChild = host.cells.containing(NSPredicate(format: "label == %@", "Linksort")).firstMatch
            if byChild.exists { return byChild }
            let byLabel = host.cells.matching(NSPredicate(format: "label == %@", "Linksort")).firstMatch
            if byLabel.exists { return byLabel }
        }
        return nil
    }

    private func waitForLinksortShareCell(timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let cell = linksortShareCell() { return cell }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        return nil
    }

    /// Taps at the element's on-screen centre through SpringBoard. `element.tap()`
    /// first waits for the element's *application* to go idle, and Safari never
    /// does while the share sheet is up.
    private func tapThroughSpringboard(_ element: XCUIElement) {
        let frame = element.frame
        springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
    }

    /// Opens Safari's share sheet on the current page and taps Linksort.
    /// Returns the sheet's Linksort cell so a caller can retry the tap.
    @discardableResult
    private func shareToLinksort() -> XCUIElement? {
        safari.activate()
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10))
        // Safari's toolbar share button (iOS ≤ 18 / wide layouts); on iOS 26's
        // compact layout sharing lives in the "⋯" page menu (`MoreMenuButton`).
        let share = safari.buttons["ShareButton"]
        if share.waitForExistence(timeout: 3) {
            share.tap()
        } else {
            // The "⋯" button lost its `MoreMenuButton` identifier in iOS 26.1.
            let more = safari.buttons.matching(NSPredicate(format: "identifier == 'MoreMenuButton' OR label == 'More'")).firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 10), "could not find Safari's share button or page menu:\n\(safari.debugDescription)")
            // A fresh Safari first shows a tip about this very menu, and the
            // first tap only dismisses it.
            var menuShare: XCUIElement?
            for _ in 1...3 where menuShare == nil {
                more.tap()
                menuShare = waitFor([.button, .cell, .staticText], "Share…", timeout: 5) ?? waitFor([.button, .cell, .staticText], "Share", timeout: 3)
            }
            XCTAssertNotNil(menuShare, "could not find Share in Safari's page menu:\n\(safari.debugDescription)")
            menuShare?.tap()
        }
        guard let linksort = waitForLinksortShareCell(timeout: 20) else {
            attach("share-sheet-without-linksort")
            XCTFail("Linksort is not in the share sheet:\n\(safari.debugDescription)")
            return nil
        }
        // Let the sheet finish sliding in, then tap.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        tapThroughSpringboard(linksort)
        return linksort
    }

    /// If the extension did not come up, the sheet's Linksort cell is still there.
    private func retryShareTap(_ cell: XCUIElement?) {
        guard let cell, linksortShareCell() != nil else { return }
        tapThroughSpringboard(cell)
    }

    /// Waits — in-process, so quickly — until the server has seen `count`
    /// saves, then grabs the screen while the card still shows the checkmark
    /// (it auto-dismisses ~1.5 s after the response).
    private func waitForSave(count: Int, cell: XCUIElement?, screenshot name: String) {
        var deadline = Date().addingTimeInterval(20)
        var retried = false
        while server.savedLinkTokens.count < count {
            if Date() > deadline {
                guard !retried else { break }
                retried = true
                retryShareTap(cell)
                deadline = Date().addingTimeInterval(20)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        attach(name)
        XCTAssertEqual(server.savedLinkTokens.count, count, "expected the share sheet to have saved. Connections: \(server.connections)")
        // Then let the card auto-dismiss before Safari is used again.
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
    }

    /// The signed-out card stays up until the user taps Cancel.
    private func expectSignedOutCard(cell: XCUIElement?, screenshot name: String) {
        var text = waitFor([.staticText], "Please sign in to the Linksort app first.", timeout: 20)
        if text == nil {
            retryShareTap(cell)
            text = waitFor([.staticText], "Please sign in to the Linksort app first.", timeout: 20)
        }
        attach(name)
        XCTAssertNotNil(text, "the share sheet still thinks it is signed in after the app signed out. Connections: \(server.connections)")
        guard let cancel = waitFor([.button], "Cancel", timeout: 5) else { return XCTFail("no Cancel button on the share card") }
        tapThroughSpringboard(cancel)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    // MARK: - The test

    func testShareSheetFollowsAppSignOutAndAccountSwitch() throws {
        app.launch()
        signOutIfSignedIn()
        signIn(as: "a@example.com")

        // Load the page to share once; Safari keeps it between the three shares.
        // A cold Safari occasionally stalls on its first load, so retry.
        var loaded = false
        for attempt in 1...3 where !loaded {
            XCUIDevice.shared.system.open(server.pageURL)
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
            loaded = safari.staticTexts["Fake page"].waitForExistence(timeout: attempt == 1 ? 20 : 30)
        }
        XCTAssertTrue(loaded, "Safari did not load the fake page. Connections: \(server.connections)\n\(safari.debugDescription)")

        // 1. Signed in as A: the share sheet saves as A.
        var cell = shareToLinksort()
        waitForSave(count: 1, cell: cell, screenshot: "share-saved-as-a")
        XCTAssertEqual(server.savedLinkTokens, ["token-a"])

        // 2. Sign out in the app: the share sheet must be signed out too.
        app.activate()
        signOutIfSignedIn()
        cell = shareToLinksort()
        expectSignedOutCard(cell: cell, screenshot: "share-signed-out")
        XCTAssertEqual(server.savedLinkTokens, ["token-a"], "nothing may be saved while signed out")

        // 3. Sign in as B: the share sheet saves as B, not A.
        app.activate()
        signIn(as: "b@example.com")
        cell = shareToLinksort()
        waitForSave(count: 2, cell: cell, screenshot: "share-saved-as-b")
        XCTAssertEqual(server.savedLinkTokens, ["token-a", "token-b"], "the share sheet saved to the previously signed-in account")

        let log = XCTAttachment(string: server.connections.joined(separator: "\n"))
        log.name = "server-connections"
        log.lifetime = .keepAlways
        add(log)
    }

    /// Only accounts with Linksort Plus can use the app, and the extensions
    /// follow: a refused account leaves no token for them, and an account that
    /// loses Plus takes its token with it.
    func testShareSheetIsSignedOutWhenTheAccountDoesNotHavePlus() throws {
        app.launch()
        signOutIfSignedIn()

        // 1. A free account is turned away at sign-in…
        submitSignIn(as: "free@example.com")
        expectTurnedAway("a free account signing in")
        attach("free-account-turned-away")

        var loaded = false
        for attempt in 1...3 where !loaded {
            XCUIDevice.shared.system.open(server.pageURL)
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
            loaded = safari.staticTexts["Fake page"].waitForExistence(timeout: attempt == 1 ? 20 : 30)
        }
        XCTAssertTrue(loaded, "Safari did not load the fake page. Connections: \(server.connections)\n\(safari.debugDescription)")

        // …and has left nothing behind for the share sheet.
        var cell = shareToLinksort()
        expectSignedOutCard(cell: cell, screenshot: "share-after-free-account")
        XCTAssertEqual(server.savedLinkTokens, [], "a refused account must not be able to save")

        // 2. An account with Plus signs in after it, and the share sheet saves.
        app.activate()
        signIn(as: "a@example.com")
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)
        cell = shareToLinksort()
        waitForSave(count: 1, cell: cell, screenshot: "share-saved-with-plus")
        XCTAssertEqual(server.savedLinkTokens, ["token-a"])

        // 3. The account loses Plus. Back in the app, the session ends…
        server.setPlan("free", for: "a@example.com")
        app.activate()
        expectTurnedAway("returning to the app after losing Plus")
        attach("lost-plus")

        // …and the share sheet is signed out with it.
        cell = shareToLinksort()
        expectSignedOutCard(cell: cell, screenshot: "share-after-losing-plus")
        XCTAssertEqual(server.savedLinkTokens, ["token-a"], "nothing may be saved after the session ended")

        // 4. A cold launch with no stored session stays on the sign-in screen.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textFields["signin-email"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["header-title"].exists)

        let log = XCTAttachment(string: server.connections.joined(separator: "\n"))
        log.name = "server-connections"
        log.lifetime = .keepAlways
        add(log)
    }
}
