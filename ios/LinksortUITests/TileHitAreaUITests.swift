import XCTest

/// A cover image is scaled to fill its frame and clipped. Clipping hides the
/// overflow but does not stop it from taking touches, so a very tall image
/// used to cover the controls of the tile above it, and a very wide one the
/// cover of the tile to its left (later grid items sit on top of earlier ones).
///
/// `-MockCoverImages` serves six links arranged so that both cases occur in
/// the one-, two- and three-column grids (`MockCoverImages.swift`). The
/// controls are tapped at their screen coordinates, which goes through real
/// hit testing: a covered button swallows the tap and the check that follows
/// fails.
@MainActor
final class TileHitAreaUITests: XCTestCase {
    private var app: XCUIApplication!

    // Mirrors of `MockServer.tallColors.block` / `wideColors.block`: the block
    // drawn in the middle of each generated image.
    private let tallBlock = (r: 255, g: 217, b: 51)
    private let wideBlock = (r: 26, g: 153, b: 89)

    private let plain = ["Cover Plain One", "Cover Plain Two"]
    private let tall = ["Cover Tall One", "Cover Tall Two"]
    private let wide = ["Cover Wide One", "Cover Wide Two"]

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-UITestMock", "-MockSignedIn", "-MockCoverImages"]
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testControlsOfTilesNextToOverflowingCoversWork() throws {
        app.launch()
        try exerciseTilesNextToOverflowingCovers()
    }

    /// iPad in landscape without the chat column: the three-column grid.
    func testControlsWorkInTheThreeColumnGrid() throws {
        try launchInLandscapeWithoutChat()
        // `AppShell`'s sidebar and its hairline; `HomeView.tileColumns` needs
        // 1000pt for three columns. An 11-inch iPad has 921pt.
        let available = app.windows.firstMatch.frame.width - 289
        try XCTSkipUnless(available >= 1000, "needs an iPad with room for three columns: 1000pt beside the sidebar, this one has \(Int(available))pt")
        XCTAssertTrue(waitForColumns { $0 == 3 }, "the grid has three columns, not \(columnCount())")
        try exerciseTilesNextToOverflowingCovers()
    }

    /// The widest grid the iPad has: two columns on an 11-inch, three on a
    /// 13-inch. `tearDown` turns the device back to portrait.
    private func launchInLandscapeWithoutChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "needs an iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(app.staticTexts["Cover Tall One"].waitForExistence(timeout: 10))
        let window = app.windows.firstMatch
        XCTAssertTrue(poll { window.frame.width > window.frame.height }, "the app is in landscape")
        // The choice is remembered between launches, so chat may be hidden already.
        let toggle = app.buttons["chat-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        if toggle.label == "Hide chat" {
            toggle.tap()
            XCTAssertTrue(poll { toggle.label == "Show chat" }, "the chat column is hidden")
        }
    }

    private func exerciseTilesNextToOverflowingCovers() throws {
        XCTAssertTrue(app.staticTexts["Cover Tall One"].waitForExistence(timeout: 10))

        // On a short phone the first tall cover starts just below the fold;
        // bring it up far enough to read, keeping the tile above it on screen.
        if !tall.contains(where: { isCoverOnScreen($0) }) {
            let window = app.windows.firstMatch.frame
            let from = screenPoint(CGPoint(x: window.midX, y: window.height * 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }

        // The fixture only tests anything if the images really load; with the
        // gradient fallback nothing overflows and every tap would work.
        let tallTile = try XCTUnwrap(tall.first { isCoverOnScreen($0) }, "a tall cover is on screen")
        assertCover(of: tallTile, shows: tallBlock)
        if let wideTile = wide.first(where: { isCoverOnScreen($0) }) {
            assertCover(of: wideTile, shows: wideBlock)
        }
        attach("tiles")

        // The tile directly above a tall cover.
        let above = try XCTUnwrap(
            tall.lazy.compactMap { self.tile(above: $0) }.first,
            "the fixture puts a plain tile above a tall cover in every grid"
        )
        exerciseControls(of: above)

        // In a multi-column grid, the tile to the left of a wide cover.
        if let neighbor = tall.first(where: { self.wideTile(rightOf: $0) != nil }) {
            exerciseControls(of: neighbor)
        }
    }

    /// iPad with the sidebar: a tile dragged by its cover is the tile that
    /// lands in the folder, even when a wide cover next to it overflows.
    ///
    /// In landscape without chat, because it needs two tiles side by side: an
    /// 11-inch iPad in portrait has only one column.
    func testDraggingATileByItsCoverMovesThatTile() throws {
        try launchInLandscapeWithoutChat()
        XCTAssertTrue(waitForColumns { $0 >= 2 }, "the grid has at least two columns, not \(columnCount())")
        let folder = app.buttons["folder-Long Reads"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "the fixed sidebar shows the folder")
        let dragged = try XCTUnwrap(tall.first { self.wideTile(rightOf: $0) != nil }, "a tall tile with a wide cover to its right")
        let neighbor = try XCTUnwrap(wideTile(rightOf: dragged))
        assertCover(of: dragged, shows: tallBlock)
        assertCover(of: neighbor, shows: wideBlock)

        let cover = try XCTUnwrap(coverCenter(of: dragged))
        screenPoint(cover).press(
            forDuration: 1.0,
            thenDragTo: folder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )

        XCTAssertTrue(app.otherElements[dragged].buttons["Folder: Long Reads"].waitForExistence(timeout: 10), "\(dragged) was filed")
        XCTAssertTrue(app.otherElements[neighbor].buttons["Add to folder"].exists, "\(neighbor) stayed where it was")
        attach("dragged-to-folder")
    }

    // MARK: - Controls

    /// Title, folder menu, favorite, view details, copy link and More: each is
    /// hittable, is tapped where it is drawn, and does its job.
    private func exerciseControls(of title: String) {
        let tile = app.otherElements[title]

        // Title → the in-app browser.
        tapOnScreen(tile.buttons["\(title), example.com"], "title of \(title)")
        let browser = app.otherElements["TopBrowserBar"]
        XCTAssertTrue(browser.waitForExistence(timeout: 10), "tapping the title of \(title) opens the link")
        browser.buttons["Close"].tap()
        // The list stays in the hierarchy under the browser, so wait for the
        // cover to finish sliding away before tapping what was behind it.
        XCTAssertTrue(browser.waitForNonExistence(timeout: 10))

        // View details → the link page.
        tapOnScreen(tile.buttons["View details"], "View details of \(title)")
        XCTAssertTrue(app.staticTexts["saved-at"].waitForExistence(timeout: 10), "View details of \(title) opens the link page")
        XCTAssertTrue(app.staticTexts[title].exists)
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(tile.buttons["Favorite link"].waitForExistence(timeout: 10))

        // Favorite → the star fills in.
        let favorite = tile.buttons["Favorite link"]
        XCTAssertFalse(favorite.isSelected)
        tapOnScreen(favorite, "Favorite of \(title)")
        expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: favorite)
        waitForExpectations(timeout: 10)

        // Copy link → the toast.
        tapOnScreen(tile.buttons["Copy link"], "Copy link of \(title)")
        let toast = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Copied URL to clipboard'")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "Copy link of \(title) copies the URL")

        // More → Edit opens the edit form.
        tapOnScreen(tile.buttons["More"], "More of \(title)")
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "More of \(title) opens its menu")
        edit.tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "Edit opens the form")
        cancel.tap()
        XCTAssertTrue(app.staticTexts["saved-at"].waitForExistence(timeout: 10))
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(tile.buttons["Add to folder"].waitForExistence(timeout: 10))

        // Folder menu → the link is filed.
        tapOnScreen(tile.buttons["Add to folder"], "folder menu of \(title)")
        // (Not the sidebar's folder button, which has the same label on iPad.)
        let longReads = app.buttons.matching(NSPredicate(format: "label == 'Long Reads' AND NOT (identifier BEGINSWITH 'folder-')")).firstMatch
        XCTAssertTrue(longReads.waitForExistence(timeout: 5), "the folder menu of \(title) opens")
        longReads.tap()
        XCTAssertTrue(tile.buttons["Folder: Long Reads"].waitForExistence(timeout: 10), "\(title) was filed")
        attach("controls-\(title)")
    }

    /// Asserts the element is hittable, then taps the screen at its centre
    /// (not `element.tap()`, which would report rather than exercise the
    /// problem).
    private func tapOnScreen(_ element: XCUIElement, _ what: String) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(what) exists")
        XCTAssertTrue(element.isHittable, "\(what) is hittable")
        let frame = element.frame
        screenPoint(CGPoint(x: frame.midX, y: frame.midY)).tap()
    }

    private func screenPoint(_ point: CGPoint) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y))
    }

    // MARK: - Geometry

    /// How many columns the grid shows, from the tiles' left edges.
    private func columnCount() -> Int {
        Set((plain + tall + wide).compactMap { tileFrame($0).map { Int($0.minX.rounded()) } }).count
    }

    /// Waits for the column count and for the tiles to stop moving: the grid
    /// slides into place when the chat column closes.
    private func waitForColumns(_ matches: (Int) -> Bool) -> Bool {
        var previous: [CGRect?] = []
        return poll {
            let frames = (plain + tall + wide).map { tileFrame($0) }
            defer { previous = frames }
            return frames == previous && matches(columnCount())
        }
    }

    private func poll(timeout: TimeInterval = 10, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            usleep(250_000)
        } while Date() < deadline
        return false
    }

    /// The tile's frame, derived from its title button, or nil for a tile the
    /// lazy grid has not created yet. The tile element's own accessibility
    /// frame is no use here: it grows to include the overflowing image.
    /// `LinkItemTile`: 16pt padding beside the title, and above it the 160pt
    /// cover, a 1pt hairline and 8pt of padding.
    private func tileFrame(_ title: String) -> CGRect? {
        let button = app.buttons["\(title), example.com"]
        guard button.exists else { return nil }
        let frame = button.frame
        return CGRect(x: frame.minX - 16, y: frame.minY - 169, width: frame.width + 32, height: 288)
    }

    private func coverCenter(of title: String) -> CGPoint? {
        tileFrame(title).map { CGPoint(x: $0.midX, y: $0.minY + 80) }
    }

    private func isCoverOnScreen(_ title: String) -> Bool {
        guard let center = coverCenter(of: title) else { return false }
        return app.windows.firstMatch.frame.insetBy(dx: 0, dy: 20).contains(center)
    }

    /// The plain tile in the same column directly above `title`, if any.
    private func tile(above title: String) -> String? {
        guard let frame = tileFrame(title) else { return nil }
        let candidates = plain.compactMap { name in tileFrame(name).map { (name, $0) } }
        return candidates
            .filter { abs($0.1.minX - frame.minX) < 2 && $0.1.maxY <= frame.minY }
            .max { $0.1.minY < $1.1.minY }?
            .0
    }

    /// The wide-cover tile in the same row to the right of `title`, if any.
    private func wideTile(rightOf title: String) -> String? {
        guard let frame = tileFrame(title) else { return nil }
        return wide.first { name in
            guard let other = tileFrame(name) else { return false }
            return abs(other.minY - frame.minY) < 2 && other.minX > frame.minX
        }
    }

    // MARK: - Pixels

    /// Waits for the centre of the tile's cover to show the block drawn in the
    /// middle of the generated image.
    private func assertCover(of title: String, shows expected: (r: Int, g: Int, b: Int), file: StaticString = #filePath, line: UInt = #line) {
        guard let point = coverCenter(of: title) else {
            return XCTFail("the tile \(title) is not in the grid", file: file, line: line)
        }
        var seen = (r: -1, g: -1, b: -1)
        let deadline = Date().addingTimeInterval(10)
        repeat {
            seen = pixel(at: point)
            if abs(seen.r - expected.r) < 24, abs(seen.g - expected.g) < 24, abs(seen.b - expected.b) < 24 { return }
            usleep(250_000)
        } while Date() < deadline
        XCTFail("the cover of \(title) shows \(seen) at its centre, not the fixture image's \(expected); did the image load?", file: file, line: line)
    }

    private func pixel(at point: CGPoint) -> (r: Int, g: Int, b: Int) {
        let window = app.windows.firstMatch
        let image = window.screenshot().image
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return (-1, -1, -1) }
        // Draw the screenshot, one pixel per point, so that the wanted point
        // lands on the 1×1 canvas. `UIImage.draw` honours the image's
        // orientation (in landscape the bitmap itself stays portrait).
        context.translateBy(x: 0, y: 1)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        image.draw(in: CGRect(origin: CGPoint(x: -point.x, y: -point.y), size: window.frame.size))
        UIGraphicsPopContext()
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func attach(_ name: String) {
        // Redrawn upright: in landscape the screenshot's bitmap stays portrait.
        let screenshot = app.screenshot().image
        let upright = UIGraphicsImageRenderer(size: screenshot.size).image { _ in screenshot.draw(at: .zero) }
        let shot = XCTAttachment(image: upright)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
