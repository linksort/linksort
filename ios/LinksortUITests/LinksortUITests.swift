import XCTest

/// Launches the app with `-UITestMock`, which swaps the network layer for an
/// in-process fake server (`MockServer.swift`) and an in-memory keychain.
@MainActor
final class LinksortUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-UITestMock"]
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func signIn(email address: String = "test@example.com") {
        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        email.tap()
        email.typeText(address)
        let password = app.secureTextFields["signin-password"]
        password.tap()
        password.typeText("secret1")
        app.buttons["signin-submit"].tap()
    }

    func testSignInRendersLinkList() throws {
        app.launch()
        signIn()

        // The home list renders the mocked links.
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mock Second Link"].exists)
        XCTAssertEqual(app.staticTexts["header-title"].label, "All")
        // The annotated link carries the highlighter indicator (1 highlight + 1 note),
        // folded into the card's accessible label.
        let indicator = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '1 highlight, 1 note'")).firstMatch
        XCTAssertTrue(indicator.exists)
    }

    /// The navigation bar is hidden, which turns the system's gesture off.
    func testSwipingFromTheLeftEdgeGoesBack() throws {
        if #unavailable(iOS 26.0) {
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the gesture for swiping back on iPad is new in iOS 26")
        }
        app.launch()
        signIn()
        let link = app.staticTexts["Mock First Link"]
        let title = app.staticTexts["header-title"]
        func swipeFromEdge(to x: CGFloat = 0.9) {
            // On iPad the page starts after `AppShell`'s sidebar and its hairline.
            let edge: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 289 + 8 : 0
            app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6))
                .withOffset(CGVector(dx: edge, dy: 0))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.6)))
        }

        XCTAssertTrue(link.waitForExistence(timeout: 10))
        // Nothing to go back to. This must not leave the app stuck.
        swipeFromEdge()
        for _ in 1...2 {
            // The title would open the in-app browser, which has a Back button too.
            app.buttons["View details"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["saved-at"].waitForExistence(timeout: 10))
            swipeFromEdge()
            XCTAssertTrue(app.staticTexts["saved-at"].waitForNonExistence(timeout: 10))
            XCTAssertEqual(title.label, "All")
            XCTAssertTrue(link.isHittable)
        }
    }

    func testSignInShowsServerErrorInline() throws {
        app.launch()

        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        email.tap()
        email.typeText("test@example.com")
        let password = app.secureTextFields["signin-password"]
        password.tap()
        password.typeText("wrongpass")
        app.buttons["signin-submit"].tap()

        let error = app.staticTexts["field-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertEqual(error.label, "Invalid credentials given.")
    }

    /// Fills in the sign-up form with the keyboard's Next and Go keys.
    private func signUp(firstName: String, email: String, password: String) {
        app.launch()
        let link = app.buttons["Don't have an account? Sign up."]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        attach("sign-in-with-sign-up-link")
        link.tap()
        let first = app.textFields["signup-first-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(app.links["Terms of service"].firstMatch.exists)
        XCTAssertTrue(app.links["Privacy policy"].firstMatch.exists)
        assertNothingAboutBuying()
        attach("sign-up")
        first.tap()
        for (field, text) in [("signup-first-name", firstName), ("signup-last-name", "Lovelace"), ("signup-email", email)] {
            app.textFields[field].typeText(text + "\n")
        }
        app.secureTextFields["signup-password"].typeText(password + "\n")
    }

    func testSignUpSignsInAndShowsTheTour() throws {
        signUp(firstName: "Ada", email: "ada@example.com", password: "secret1")
        XCTAssertTrue(app.staticTexts["Welcome to Linksort!"].waitForExistence(timeout: 15))
        attach("sign-up-tour")
        app.buttons["Got it"].tap()
        app.buttons["Next"].tap()
        XCTAssertTrue(element(containing: "Add personal tags to your links").waitForExistence(timeout: 5))
        app.buttons["Skip"].tap()
        XCTAssertTrue(app.staticTexts["header-title"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "To save a link in any app, tap the Share button").waitForExistence(timeout: 10))
        attach("sign-up-first-list")
    }

    func testSignUpShowsServerErrorsUnderTheFields() throws {
        signUp(firstName: "", email: "taken@example.com", password: "123")
        XCTAssertTrue(app.staticTexts["This field is required."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["This field must be at least 6 characters long."].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "field-error").count, 2)
        // Screenshots leave out what is in a password field.
        XCTAssertEqual((app.secureTextFields["signup-password"].value as? String)?.count, 3, "the password is kept")
        attach("sign-up-errors")

        type("Ada", into: app.textFields["signup-first-name"])
        app.secureTextFields["signup-password"].tap()
        app.secureTextFields["signup-password"].typeText("secret1\n")
        XCTAssertTrue(app.staticTexts["This email has already been registered."].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts.matching(identifier: "field-error").count, 1)
        attach("sign-up-email-taken")
    }

    // The mock server doesn't answer "silent@example.com" and has no
    // connection for "offline@example.com".

    func testNothingLeavesTheSignUpFormWhileItIsSending() throws {
        signUp(firstName: "Ada", email: "silent@example.com", password: "secret1")
        assertDisabled("signup-submit", "Sign in", "Already have an account? Sign in.")
        attach("sign-up-sending")
    }

    func testNothingLeavesTheSignInFormWhileItIsSending() throws {
        app.launch()
        signIn(email: "silent@example.com")
        assertDisabled("signin-submit", "Sign up", "I forgot my password.", "Don't have an account? Sign up.", "Sign in with linksort.com")
        attach("sign-in-sending")
    }

    private func assertDisabled(_ buttons: String..., file: StaticString = #filePath, line: UInt = #line) {
        for name in buttons {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), name, file: file, line: line)
            let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == false"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 15), .completed, "\(name) is still active", file: file, line: line)
        }
    }

    func testAConnectionErrorIsNotShownAsAnEmailError() throws {
        signUp(firstName: "Ada", email: "offline@example.com", password: "secret1")
        XCTAssertTrue(app.staticTexts["form-error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["field-error"].exists)
        attach("sign-up-offline")

        // The form is usable again, and so is the way out of it.
        XCTAssertTrue(app.buttons["signup-submit"].isEnabled)
        app.buttons["Sign in"].firstMatch.tap()
        signIn(email: "offline@example.com")
        XCTAssertTrue(app.staticTexts["form-error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["field-error"].exists)
        attach("sign-in-offline")

        app.buttons["I forgot my password."].tap()
        XCTAssertTrue(app.staticTexts["Forgot password"].waitForExistence(timeout: 10))
        let email = app.textFields.firstMatch
        email.tap()
        email.typeText("offline@example.com\n")
        XCTAssertTrue(app.staticTexts["form-error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["field-error"].exists)
        attach("forgot-password-offline")
    }

    func testTheSignUpFormDoesNotShowBehindTheClock() throws {
        app.launch()
        let link = app.buttons["Don't have an account? Sign up."]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        let heading = app.staticTexts["Sign up"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        // The page starts right below the status bar with its 64-point header.
        // Look at the lowest points of the status bar, below the clock.
        let statusBarBottom = app.buttons["Sign in"].firstMatch.frame.midY - 32
        let strip = CGRect(x: heading.frame.minX, y: statusBarBottom - 8, width: heading.frame.width, height: 6)

        // Scroll the heading there. The first few points of a drag don't scroll.
        let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: strip.midY - heading.frame.midY - 5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        attach("sign-up-scrolled")
        XCTAssertLessThan(abs(heading.frame.midY - strip.midY), 8, "the heading is behind the status bar")
        XCTAssertGreaterThan(darkestPixel(in: strip), 240, "the heading shows behind the clock")
    }

    /// The lowest colour value (0 to 255) in part of the screen.
    private func darkestPixel(in rect: CGRect) -> UInt8 {
        let image = app.screenshot().image
        let width = Int(rect.width), height = Int(rect.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        image.draw(in: CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: app.windows.firstMatch.frame.size))
        UIGraphicsPopContext()
        return bytes.min() ?? 0
    }

    func testLinkReviewShowsChoiceButtonsAndTapSendsReply() throws {
        app.launchArguments += ["-MockSignedIn", "-MockLinkReview", "-MockRoute", "chat"]
        app.launch()
        let choice = app.buttons["chat-choice"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons.matching(identifier: "chat-choice").count, 3)
        XCTAssertFalse(app.staticTexts["```choices"].exists)
        app.buttons.matching(identifier: "chat-choice").element(boundBy: 0).tap()
        // The option text is echoed as the user's message and the reply streams in
        // (bubbles are combined accessibility elements, so match on label).
        let userBubble = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'You: Yes, do it'")).firstMatch
        XCTAssertTrue(userBubble.waitForExistence(timeout: 10))
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Created Couch Options'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        // Answered prompts are inactive.
        XCTAssertFalse(app.buttons.matching(identifier: "chat-choice").element(boundBy: 0).isEnabled)
        attach("link-review-answered")
    }

    /// Tool runs render as one activity card with plain-language copy; raw
    /// tool names never show. "Clear Chat" after the last message goes
    /// back to the empty chat.
    func testChatRendersToolActivityCard() throws {
        app.launchArguments += ["-MockSignedIn", "-MockRoute", "chat?send=hello"]
        app.launch()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Looked through your links'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Done'")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'get_links'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["new-chat"].exists)
        let clear = app.buttons["clear-chat"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        attach("chat-activity")

        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 10))
        XCTAssertFalse(reply.exists)
        XCTAssertFalse(app.buttons["new-chat"].isEnabled)
        attach("chat-cleared")
    }

    func testOpenLinkDetailFromList() throws {
        app.launch()
        signIn()

        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        app.buttons["View details"].firstMatch.tap()
        // Article-first page: the meta row, the title and the Notebook toggle.
        XCTAssertTrue(app.staticTexts["saved-at"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mock First Link"].exists)
        XCTAssertTrue(app.staticTexts["Article"].exists)
        XCTAssertTrue(app.buttons["toggle-notebook"].exists)
        // The legacy sections are gone.
        XCTAssertFalse(app.staticTexts["Saved At"].exists)
        XCTAssertFalse(app.staticTexts["Corpus"].exists)
    }

    /// The Notebook sheet lists the note and the highlight cards; removing a
    /// highlight updates the toggle's count.
    func testNotebookShowsNoteAndHighlightCards() throws {
        app.launchArguments += ["-MockSignedIn", "-MockRoute", "detail?id=l1"]
        app.launch()
        let toggle = app.buttons["toggle-notebook"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "2 items")
        // On wide layouts the column is already open for an annotated link;
        // on phones the toggle opens the sheet.
        if !app.textViews["notes-editor"].exists { toggle.tap() }

        XCTAssertTrue(app.textViews["notes-editor"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textViews["notes-editor"].value as? String, "Read this before the index-card talk.")
        let quote = app.buttons["highlight-card-quote"].firstMatch
        XCTAssertTrue(quote.exists)
        XCTAssertTrue(quote.label.contains("The filing was the thinking."))
        XCTAssertEqual(app.textViews["highlight-card-note"].firstMatch.value as? String, "Nice line.")
        attach("notebook-sheet")

        // Remove the highlight from its menu.
        app.buttons["highlight-card-menu"].firstMatch.tap()
        let remove = app.buttons["Remove highlight"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let empty = app.staticTexts["Select some text in the article to highlight it."]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        if app.buttons["notebook-close"].exists {
            app.buttons["notebook-close"].tap()
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1 items")
    }

    /// Notes & highlights swaps every card for a note card; its quote opens the
    /// link page scrolled to the highlight.
    func testNotesViewShowsNoteCardsAndQuoteOpensArticle() throws {
        app.launchArguments += ["-MockSignedIn", "-MockRoute", "filters?annotated=1"]
        app.launch()
        XCTAssertTrue(app.staticTexts["header-title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["header-title"].label, "Notes & highlights")
        let card = app.otherElements["note-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["note-card-note"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Mock Second Link"].exists, "only annotated links are listed")
        attach("notes-view")

        app.buttons["note-card-highlight"].firstMatch.tap()
        XCTAssertTrue(app.buttons["toggle-notebook"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 5))
        // The article's marks are rendered in the web view.
        let mark = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The filing was the thinking.'")).firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 25), "WebKit can take a while to spin up on a cold simulator")
        attach("detail-from-note-card")

        // Tapping the mark opens its popover with the note; Close dismisses it.
        mark.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.9)).tap()
        let popover = app.otherElements["highlight-popover"]
        XCTAssertTrue(popover.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Nice line."].exists)
        attach("highlight-popover")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertFalse(popover.waitForExistence(timeout: 2))
    }

    /// Selecting text in the article shows the selection pill; "Highlight"
    /// posts the quote, paints the mark and bumps the Notebook count.
    func testSelectingArticleTextCreatesHighlight() throws {
        app.launchArguments += ["-MockSignedIn", "-MockRoute", "detail?id=l1"]
        app.launch()
        let toggle = app.buttons["toggle-notebook"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "2 items")

        let paragraph = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Index cards were the first database'")).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 25))
        // A long press selects the word under the finger.
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.2)).press(forDuration: 1.5)

        let pill = app.buttons["selection-highlight"]
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "the selection pill appears under the selection")
        attach("selection-pill")
        pill.tap()

        // The server (mock) accepted it: one more item in the Notebook.
        let bumped = NSPredicate(format: "value == '3 items'")
        expectation(for: bumped, evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(pill.exists, "the pill goes away once the highlight is created")
        if !app.textViews["notes-editor"].exists { toggle.tap() }
        XCTAssertTrue(app.staticTexts["HIGHLIGHTS · 2"].waitForExistence(timeout: 10))
        attach("notebook-after-highlight")
    }

    // MARK: - Plans: a free account has everything but the AI features

    private var plusPrompt: XCUIElement { app.descendants(matching: .any)["plus-prompt"] }

    private func assertPlusPrompt(contains text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(plusPrompt.waitForExistence(timeout: 15), "the Plus prompt shows", file: file, line: line)
        let description = plusPrompt.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(description.exists, file: file, line: line)
        XCTAssertTrue(description.isHittable, "on screen, not under the keyboard", file: file, line: line)
        XCTAssertEqual(plusPrompt.buttons.count, 0, file: file, line: line)
        XCTAssertEqual(plusPrompt.links.count, 0, file: file, line: line)
        assertNothingAboutBuying(file: file, line: line)
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func assertNothingAboutBuying(file: StaticString = #filePath, line: UInt = #line) {
        let words = ["upgrade", "subscribe", "subscription", "price", "pricing", "buy", "purchase", "checkout", "billing", "$"]
        let format = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " OR ")
        let offenders = app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: words))
        XCTAssertEqual(offenders.count, 0, "\(offenders.allElementsBoundByIndex.map(\.label))", file: file, line: line)
    }

    private func type(_ text: String, into field: XCUIElement) {
        // At the trailing end, so the caret is after whatever is there.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        if let existing = field.value as? String, !existing.isEmpty, existing != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        field.typeText(text)
    }

    func testFreeAccountSignsInAndSeesItsLinks() throws {
        app.launch()
        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        type("free@example.com", into: email)
        type("secret1", into: app.secureTextFields["signin-password"])
        app.buttons["signin-submit"].tap()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mock Second Link"].exists)
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)
        XCTAssertFalse(plusPrompt.exists)
        assertNothingAboutBuying()
        attach("free-list")
    }

    /// "Sign in with linksort.com" ends in `linksort://oauth-callback?token=…`.
    func testFreeAccountSignsInByTheWebSignInCallback() throws {
        app.launch()
        XCTAssertTrue(app.textFields["signin-email"].waitForExistence(timeout: 10))
        app.open(URL(string: "linksort://oauth-callback?token=mock-free-token")!)
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
    }

    func testFreeAccountLinkWithoutASummaryShowsThePlusPrompt() throws {
        app.launchArguments += ["-MockSignedIn", "-MockFreePlan", "-MockRoute", "detail?id=l2"]
        app.launch()
        assertPlusPrompt(contains: "Linksort Plus includes AI summaries")
        XCTAssertFalse(app.descendants(matching: .any)["summary-card"].exists)
        attach("free-link-without-summary")
    }

    func testFreeAccountKeepsAnExistingSummary() throws {
        app.launchArguments += ["-MockSignedIn", "-MockFreePlan", "-MockRoute", "detail?id=l1"]
        app.launch()
        let summary = app.descendants(matching: .any)["summary-card"].webViews.staticTexts["Summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        XCTAssertFalse(plusPrompt.exists)
        XCTAssertTrue(app.buttons["Auto tag Technology"].exists, "existing auto tags stay")
        attach("free-link-with-summary")
    }

    /// The old chat is there to read; sending shows the prompt and leaves the
    /// message in the composer.
    func testFreeAccountReadsOldChatsAndKeepsItsDraft() throws {
        app.launchArguments += ["-MockSignedIn", "-MockFreePlan", "-MockRoute", "chat"]
        app.launch()
        XCTAssertTrue(element(containing: "What did I save about index cards?").waitForExistence(timeout: 15))
        XCTAssertFalse(plusPrompt.exists, "nothing in the way of reading")
        attach("free-old-chat")

        let input = app.textViews["chat-input"]
        input.tap()
        input.typeText("Tidy my links")
        app.buttons["chat-send"].tap()
        assertPlusPrompt(contains: "Linksort Plus includes an AI assistant")
        XCTAssertEqual(input.value as? String, "Tidy my links")
        XCTAssertTrue(element(containing: "What did I save about index cards?").exists)
        attach("free-chat-prompt")
    }

    /// The graph opens, and the sidebar still has folders and existing tags.
    func testFreeAccountGraphAndSidebar() throws {
        app.launchArguments += ["-MockSignedIn", "-MockFreePlan", "-MockRoute", "graph"]
        app.launch()
        XCTAssertTrue(element(containing: "Graph of 2 links").waitForExistence(timeout: 15))
        XCTAssertFalse(plusPrompt.exists)
        attach("free-graph")

        app.terminate()
        app.launchArguments[app.launchArguments.count - 1] = "sidebar"
        app.launch()
        XCTAssertTrue(app.buttons["folder-Long Reads"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Technology"].exists)
        attach("free-sidebar")
    }

    /// Losing Plus while signed in: back from the background, the app is as
    /// it was.
    func testLosingPlusKeepsTheAccountSignedIn() throws {
        app.launchArguments += ["-MockSignedIn", "-MockLosesPlus"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))

        leaveAndReturn()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["signin-email"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)
    }

    /// The server refuses (402) what the app thought the account had: the
    /// prompt shows, the message goes back to the composer, and the user
    /// stays signed in.
    func testRefusedChatMessageShowsThePlusPrompt() throws {
        app.launchArguments += ["-MockSignedIn", "-MockUpgradeRequired", "-MockLosesPlus", "-MockRoute", "chat?send=hello"]
        app.launch()
        assertPlusPrompt(contains: "Linksort Plus includes an AI assistant")
        XCTAssertEqual(app.textViews["chat-input"].value as? String, "hello")
        XCTAssertTrue(app.buttons["new-chat"].exists, "still signed in, with the chat open")
        XCTAssertFalse(element(containing: "This isn't available right now.").exists)
        attach("refused-chat-message")
    }

    func testRefusedSummaryShowsThePlusPrompt() throws {
        app.launchArguments += ["-MockSignedIn", "-MockUpgradeRequired", "-MockRoute", "detail?id=l2"]
        app.launch()
        assertPlusPrompt(contains: "Linksort Plus includes AI summaries")
        XCTAssertFalse(element(containing: "This isn't available right now.").exists)
    }

    private func leaveAndReturn() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
    }

    /// The account gets Plus while the page of a refused summary is open.
    func testGettingPlusWithTheLinkPageOpenAddsTheSummary() throws {
        app.launchArguments += ["-MockSignedIn", "-MockUpgradeRequired", "-MockLosesPlus", "-MockRegainsPlus", "-MockRoute", "detail?id=l2"]
        app.launch()
        assertPlusPrompt(contains: "Linksort Plus includes AI summaries")
        leaveAndReturn()
        let summary = app.descendants(matching: .any)["summary-card"].webViews.staticTexts["A fresh summary."]
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        XCTAssertFalse(plusPrompt.exists)
        attach("summary-after-getting-plus")
    }

    func testFreeAccountWithoutAutoTagsHasAGraph() throws {
        app.launchArguments += ["-MockSignedIn", "-MockFreePlan", "-MockNoAutoTags", "-MockRoute", "graph"]
        app.launch()
        XCTAssertTrue(element(containing: "Graph of 2 links").waitForExistence(timeout: 15))
        attach("graph-folders-and-personal-tags")

        app.terminate()
        app.launchArguments += ["-MockUnsorted"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Nothing to connect yet."].waitForExistence(timeout: 15))
        assertNothingAboutBuying()
        attach("graph-empty")
    }

    /// Saved from the share sheet or Safari: the link is there on return, and
    /// the search is still on.
    func testALinkSavedOutsideTheAppShowsOnReturn() throws {
        app.launchArguments += ["-MockSignedIn", "-MockSavesInBackground", "-MockRoute", "filters?search=Link"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 15))
        let title = app.staticTexts["header-title"].label
        XCTAssertTrue(title.contains("Link"), title)
        leaveAndReturn()
        XCTAssertTrue(app.staticTexts["Mock Shared Link"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["header-title"].label, title)
        attach("list-after-saving-elsewhere")
    }

    func testAFailedChatMessageGoesBackToTheComposer() throws {
        app.launchArguments += ["-MockSignedIn", "-MockChatFails", "-MockRoute", "chat"]
        app.launch()
        let input = app.textViews["chat-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        input.typeText("Tidy my links")
        app.buttons["chat-send"].tap()
        XCTAssertTrue(element(containing: "Failed to send message").waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "value == 'Tidy my links'"), evaluatedWith: input)
        waitForExpectations(timeout: 10)
        attach("failed-chat-message")
    }

    /// A tap just inside a control's trailing edge belongs to that control,
    /// not to the next one in the row.
    func testTapNearAControlsEdgeStaysOnThatControl() throws {
        app.launchArguments += ["-MockSignedIn"]
        app.launch()
        let tile = app.otherElements["Mock First Link"]
        let favorite = tile.buttons["Favorite link"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 10))
        XCTAssertTrue(favorite.isSelected)

        tapInsideTrailingEdge(of: favorite)
        expectation(for: NSPredicate(format: "isSelected == false"), evaluatedWith: favorite)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.staticTexts["saved-at"].exists, "the tap stayed off View details")

        tapInsideTrailingEdge(of: tile.buttons["View details"])
        XCTAssertTrue(app.staticTexts["saved-at"].waitForExistence(timeout: 10), "the tap stayed off Copy link")
    }

    private func tapInsideTrailingEdge(of element: XCUIElement) {
        let frame = element.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.maxX - 4, dy: frame.midY))
            .tap()
    }

    /// The always-visible sidebar search field filters the list; × clears it.
    func testSidebarSearchFiltersTheList() throws {
        app.launchArguments += ["-MockSignedIn"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        app.buttons["open-sidebar"].tap()
        let field = app.textFields["sidebar-search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Second\n")
        XCTAssertTrue(app.staticTexts["Mock Second Link"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Mock First Link"].exists)
        XCTAssertEqual(app.staticTexts["header-title"].label, "Searching for \"Second\" in All")
        // "Clear search" in the footer resets the filter.
        app.buttons["Clear search"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["header-title"].label, "All")
    }

    /// A selected row's grey background starts to the left of its icon; the
    /// section around it must not cut that part off.
    func testSelectedSidebarRowKeepsItsLeftEdge() throws {
        app.launchArguments += ["-MockSignedIn"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        for name in ["folder-Long Reads", "Technology"] {
            app.buttons["open-sidebar"].tap()
            let row = app.buttons[name]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            // Choosing a row closes the drawer.
            XCTAssertTrue(row.waitForNonExistence(timeout: 5))
            app.buttons["open-sidebar"].tap()
            let field = app.textFields["sidebar-search"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertTrue(row.isSelected)
            attach("selected-\(name)")
            let edge = CGRect(x: row.frame.minX + 2, y: row.frame.midY - 2, width: 4, height: 4)
            XCTAssertLessThan(darkestPixel(in: edge), 245, "\(name) has its background at its left edge")
            app.buttons["Close navigation"].tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        }
    }

    // MARK: - AI consent

    private var consentPrompt: XCUIElement { app.descendants(matching: .any)["ai-consent-prompt"] }
    private var allowButton: XCUIElement { app.buttons["ai-consent-allow"] }

    private func launchUnanswered(_ route: String? = nil) {
        app.launchArguments += ["-MockSignedIn", "-MockAIUnanswered"] + (route.map { ["-MockRoute", $0] } ?? [])
        app.launch()
    }

    /// The question opens by itself; swiping it away answers nothing.
    private func swipeConsentAway() {
        XCTAssertTrue(allowButton.waitForExistence(timeout: 15))
        // `swipeDown` on the heading is too short to close the sheet.
        app.staticTexts["Use AI in Linksort?"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(allowButton.waitForNonExistence(timeout: 10))
    }

    func testTheConsentScreenNamesWhoReceivesWhat() throws {
        launchUnanswered()
        XCTAssertTrue(allowButton.waitForExistence(timeout: 15))
        for name in ["AWS Bedrock", "Google Cloud", "Context.dev, String or Diffbot", "Iframely", "Reading pages stays on either way", "Reading a page isn't an AI feature.", "applies to the app and the web"] {
            XCTAssertTrue(element(containing: name).exists, name)
        }
        XCTAssertTrue(app.buttons["ai-consent-dont-allow"].isHittable)
        assertNothingAboutBuying()
        attach("ai-consent")
        app.swipeUp()
        attach("ai-consent-scrolled")
    }

    /// "Don't allow" keeps the links and turns AI off; Account turns it on again.
    func testDontAllowKeepsTheAppAndAccountChangesTheAnswer() throws {
        launchUnanswered()
        XCTAssertTrue(allowButton.waitForExistence(timeout: 15))
        app.buttons["ai-consent-dont-allow"].tap()
        XCTAssertTrue(allowButton.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mock First Link"].exists)

        app.buttons["user-menu"].tap()
        app.buttons["Manage account"].tap()
        let status = app.staticTexts["ai-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "AI is off for this account.")
        for _ in 1...3 where !app.buttons["ai-consent-review"].isHittable { app.swipeUp() }
        attach("account-ai-off")
        app.buttons["ai-consent-review"].tap()
        XCTAssertTrue(allowButton.waitForExistence(timeout: 10))
        allowButton.tap()
        let off = app.buttons["ai-turn-off"]
        XCTAssertTrue(off.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "AI is on for this account.")
        attach("account-ai-on")
        off.tap()
        XCTAssertTrue(app.buttons["ai-consent-review"].waitForExistence(timeout: 10))
    }

    /// Sending before the answer brings up the question, keeps the message and
    /// sends nothing. The mock answers 500 to an AI request before "Allow".
    func testChatAsksBeforeTheFirstMessage() throws {
        launchUnanswered("chat")
        let input = app.textViews["chat-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        XCTAssertTrue(consentPrompt.exists)
        XCTAssertFalse(allowButton.waitForExistence(timeout: 3), "the question must not open over the chat by itself")
        attach("chat-ai-unanswered")
        input.tap()
        input.typeText("hello")
        app.buttons["chat-send"].tap()
        XCTAssertTrue(allowButton.waitForExistence(timeout: 10))
        XCTAssertFalse(element(containing: "Failed").exists)
        allowButton.tap()
        XCTAssertTrue(consentPrompt.waitForNonExistence(timeout: 10))
        XCTAssertEqual(input.value as? String, "hello")
        app.buttons["chat-send"].tap()
        XCTAssertTrue(element(containing: "Looked through your links").waitForExistence(timeout: 15))
    }

    func testLargeTextKeepsTheMessageBoxAboveTheKeyboard() throws {
        let launchArguments = app.launchArguments
        for size in ["XXXL", "AccessibilityXXXL"] {
            for (prompt, arguments) in [(consentPrompt, ["-MockAIUnanswered", "-MockRoute", "chat"]), (plusPrompt, ["-MockUpgradeRequired", "-MockLosesPlus", "-MockRoute", "chat?send=hello"])] {
                app.launchArguments = launchArguments + ["-MockSignedIn", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"] + arguments
                app.launch()
                XCTAssertTrue(prompt.waitForExistence(timeout: 15), size)
                let input = app.textViews["chat-input"]
                input.tap()
                input.typeText("more")
                attach("chat-\(prompt.identifier)-\(size)")
                let keyboard = app.keyboards.firstMatch
                let bottom = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
                XCTAssertLessThanOrEqual(input.frame.maxY, bottom, size)
                XCTAssertLessThanOrEqual(app.buttons["chat-send"].frame.maxY, bottom, size)
                XCTAssertTrue(prompt.staticTexts["AI assistant"].isHittable, "the card is still on screen at \(size)")
            }
        }
    }

    /// The question waits for the tour, then opens. Closing it answers nothing.
    func testTheQuestionWaitsForTheTourAndCanBeClosed() throws {
        launchUnanswered("tour")
        let skip = app.buttons["Skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 15))
        XCTAssertFalse(allowButton.waitForExistence(timeout: 3))
        skip.tap()
        swipeConsentAway()
        XCTAssertFalse(allowButton.waitForExistence(timeout: 3), "asked once per launch")

        app.buttons["user-menu"].tap()
        app.buttons["Manage account"].tap()
        let status = app.staticTexts["ai-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "AI is off in this app until you choose.")
    }

    func testTheQuestionWaitsForTheSidebarToClose() throws {
        launchUnanswered("sidebar")
        XCTAssertTrue(app.textFields["sidebar-search"].waitForExistence(timeout: 15))
        XCTAssertFalse(allowButton.waitForExistence(timeout: 3))
        // Beside the drawer.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(allowButton.waitForExistence(timeout: 10))
    }

    func testALinkPageAsksBeforeTheFirstSummary() throws {
        launchUnanswered("detail?id=l2")
        swipeConsentAway()
        XCTAssertTrue(consentPrompt.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["summary-card"].exists)
        attach("link-ai-unanswered")
        app.buttons["ai-consent-review"].tap()
        XCTAssertTrue(allowButton.waitForExistence(timeout: 10))
        allowButton.tap()
        XCTAssertTrue(app.descendants(matching: .any)["summary-card"].webViews.staticTexts["A fresh summary."].waitForExistence(timeout: 15))
        XCTAssertFalse(consentPrompt.exists)
    }

    func testAIDeclinedElsewhereShowsInTheChat() throws {
        app.launchArguments += ["-MockSignedIn", "-MockAIDeclinedElsewhere", "-MockRoute", "chat?send=hello"]
        app.launch()
        XCTAssertTrue(consentPrompt.waitForExistence(timeout: 15))
        XCTAssertTrue(consentPrompt.staticTexts["AI is turned off"].exists)
        XCTAssertEqual(app.textViews["chat-input"].value as? String, "hello")
        XCTAssertFalse(plusPrompt.exists)
        attach("chat-ai-declined")
    }

    func testAFreeAccountIsNotAskedAboutAI() throws {
        app.launchArguments += ["-MockFreePlan"]
        launchUnanswered()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertFalse(allowButton.waitForExistence(timeout: 4))
    }
}
