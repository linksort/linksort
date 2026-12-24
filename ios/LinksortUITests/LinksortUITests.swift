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

    private func signIn() {
        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        email.tap()
        email.typeText("test@example.com")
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
    /// tool names never show. The header has "New chat" instead of "Clear Chat".
    func testChatRendersToolActivityCard() throws {
        app.launchArguments += ["-MockSignedIn", "-MockRoute", "chat?send=hello"]
        app.launch()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Looked through your links'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Done'")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'get_links'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["new-chat"].exists)
        XCTAssertFalse(app.buttons["clear-chat"].exists)
        attach("chat-activity")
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

    // MARK: - Plans: only accounts with Linksort Plus can use the app

    private let plusRequired = "This app is for Linksort Plus members. This account doesn't have Linksort Plus."

    /// The sign-in screen is showing the notice, the app is not, and nothing on
    /// screen talks about buying.
    private func assertTurnedAway(file: StaticString = #filePath, line: UInt = #line) {
        let notice = app.staticTexts["signed-out-reason"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "the notice is on the sign-in screen", file: file, line: line)
        XCTAssertEqual(notice.label, plusRequired, file: file, line: line)
        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.exists, "still on the sign-in screen", file: file, line: line)
        XCTAssertTrue(notice.isHittable, "the notice is on screen, not under the keyboard", file: file, line: line)
        XCTAssertFalse(notice.frame.intersects(email.frame), "the notice doesn't cover the form", file: file, line: line)
        XCTAssertFalse(app.staticTexts["header-title"].exists, "the app is not showing", file: file, line: line)
        XCTAssertFalse(app.staticTexts["Mock First Link"].exists, file: file, line: line)
        assertNothingAboutBuying(file: file, line: line)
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

    /// A free account stays on the sign-in screen with the notice; a Plus
    /// account can then sign in and the notice is gone.
    func testFreeAccountIsTurnedAwayAtSignInAndAPlusAccountCanFollow() throws {
        app.launch()
        let email = app.textFields["signin-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        type("free@example.com", into: email)
        type("secret1", into: app.secureTextFields["signin-password"])
        app.buttons["signin-submit"].tap()
        assertTurnedAway()
        attach("free-account-turned-away")

        type("test@example.com", into: email)
        type("secret1", into: app.secureTextFields["signin-password"])
        app.buttons["signin-submit"].tap()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)
    }

    /// "Sign in with linksort.com" ends in `linksort://oauth-callback?token=…`.
    /// A free account's token is refused the same way; a Plus account's is not.
    func testFreeAccountIsTurnedAwayByTheWebSignInCallback() throws {
        app.launch()
        XCTAssertTrue(app.textFields["signin-email"].waitForExistence(timeout: 10))
        app.open(URL(string: "linksort://oauth-callback?token=mock-free-token")!)
        assertTurnedAway()

        app.open(URL(string: "linksort://oauth-callback?token=mock-token-1234")!)
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)
    }

    /// A token stored while the account had Plus: at launch the app goes
    /// straight to the sign-in screen.
    func testStoredSessionOfAnAccountThatIsNowFreeEndsAtLaunch() throws {
        app.launchArguments += ["-MockSignedIn", "-MockFreePlan"]
        app.launch()
        assertTurnedAway()
    }

    /// Losing Plus while signed in: back from the background, the app signs
    /// out with the notice.
    func testLosingPlusSignsOutOnReturningToTheApp() throws {
        app.launchArguments += ["-MockSignedIn", "-MockLosesPlus"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Mock First Link"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        assertTurnedAway()
        attach("lost-plus")
    }

    /// A refused AI request (402) from an account that still has Plus: a
    /// neutral error, nothing about upgrading, and the user stays signed in.
    func testRefusedAIRequestShowsANeutralError() throws {
        app.launchArguments += ["-MockSignedIn", "-MockUpgradeRequired", "-MockRoute", "chat?send=hello"]
        app.launch()
        let toast = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "This isn't available right now.")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 15))
        assertNothingAboutBuying()
        XCTAssertTrue(app.buttons["new-chat"].exists, "still signed in, with the chat open")
        XCTAssertFalse(app.staticTexts["signed-out-reason"].exists)
        attach("ai-unavailable")
    }

    /// The same refusal for an account that has lost Plus: the user refresh
    /// that follows says so, and the app signs out with the notice.
    func testRefusedAIRequestSignsOutAnAccountThatLostPlus() throws {
        app.launchArguments += ["-MockSignedIn", "-MockUpgradeRequired", "-MockLosesPlus", "-MockRoute", "chat?send=hello"]
        app.launch()
        assertTurnedAway()
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "This isn't available right now.")).firstMatch.exists)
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
}
