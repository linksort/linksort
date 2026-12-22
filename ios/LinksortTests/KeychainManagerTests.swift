import XCTest
@testable import Linksort
import LinksortKit

/// The app, the Share Extension and the Safari extension each hold their own
/// `KeychainManager` in their own process. These tests use two instances the
/// same way: whatever one writes, the other must see on its next read — with
/// no in-memory copy surviving a sign-out or an account switch.
final class KeychainManagerTests: XCTestCase {
    private let service = "com.linksort.Linksort.tests"
    private var account = ""

    override func setUp() {
        super.setUp()
        account = "bearer_token_" + UUID().uuidString
    }

    override func tearDown() {
        KeychainManager(accessGroup: nil, service: service, account: account).deleteToken()
        super.tearDown()
    }

    private func make() -> KeychainManager {
        KeychainManager(accessGroup: nil, service: service, account: account)
    }

    func testAnotherInstanceSeesSavedToken() {
        let app = make(), ext = make()
        XCTAssertNil(ext.getToken())
        XCTAssertTrue(app.saveToken("token-a"))
        XCTAssertEqual(ext.getToken(), "token-a")
        XCTAssertTrue(ext.hasToken())
    }

    func testSignOutIsSeenByAnotherInstanceThatAlreadyRead() {
        let app = make(), ext = make()
        app.saveToken("token-a")
        XCTAssertEqual(ext.getToken(), "token-a", "the extension has read the token once")

        app.deleteToken()
        XCTAssertNil(ext.getToken(), "a sign-out in the app must sign the extension out")
        XCTAssertFalse(ext.hasToken())
    }

    func testAccountSwitchIsSeenByAnotherInstanceThatAlreadyRead() {
        let app = make(), ext = make()
        app.saveToken("token-a")
        XCTAssertEqual(ext.getToken(), "token-a")

        app.deleteToken()
        app.saveToken("token-b")
        XCTAssertEqual(ext.getToken(), "token-b", "the extension must save to the newly signed-in account")
    }

    func testSaveReplacesRatherThanDuplicates() {
        let app = make()
        app.saveToken("token-a")
        app.saveToken("token-b")
        XCTAssertEqual(make().getToken(), "token-b")
        app.deleteToken()
        XCTAssertNil(make().getToken(), "one delete removes everything that was ever saved")
    }
}
