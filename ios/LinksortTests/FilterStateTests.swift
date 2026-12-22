import XCTest
import LinksortKit
@testable import Linksort

@MainActor
final class FilterStateTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "FilterStateTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeFilters() -> FilterState {
        FilterState(persistence: FilterPersistence(defaults: defaults))
    }

    func testDefaults() {
        let f = makeFilters()
        XCTAssertEqual(f.sort, .newestFirst)
        XCTAssertEqual(f.group, .none)
        XCTAssertEqual(f.view, .tiles)
        XCTAssertEqual(f.query, LinkQuery())
        XCTAssertEqual(f.headerTitle(folderName: "All"), "All")
    }

    func testSortAndGroupArePersistedPerContext() {
        let f = makeFilters()
        f.toggleSort()
        f.toggleGroup()
        XCTAssertEqual(f.sort, .oldestFirst)
        XCTAssertEqual(f.group, .day)

        // Another context falls back to the root default.
        f.goToFolder("folder-1")
        XCTAssertEqual(f.sort, .oldestFirst, "root value is the default for other contexts (web: sort[index] || sort.root)")
        f.toggleSort()
        XCTAssertEqual(f.sort, .newestFirst)

        // Back at root: original values survive and were persisted.
        f.goToFolder(Folder.rootID)
        XCTAssertEqual(f.sort, .oldestFirst)
        XCTAssertEqual(f.group, .day)

        let fresh = makeFilters()
        XCTAssertEqual(fresh.sort, .oldestFirst)
        XCTAssertEqual(fresh.group, .day)
        fresh.goToFolder("folder-1")
        XCTAssertEqual(fresh.sort, .newestFirst)
    }

    func testViewSettingPersistedPerContext() {
        let f = makeFilters()
        f.setView(.condensed)
        f.goToTag("Food & Drink")
        XCTAssertEqual(f.view, .condensed, "falls back to root")
        f.setView(.tall)
        XCTAssertEqual(makeFilters().view, .condensed)
        let fresh = makeFilters()
        fresh.goToTag("Food & Drink")
        XCTAssertEqual(fresh.view, .tall)
        XCTAssertEqual(fresh.contextIndex, "rootFood & Drink")
    }

    func testFolderNavigationClearsTagsAndPage() {
        let f = makeFilters()
        f.goToTag("A/B")
        f.goToNextPage()
        f.goToUserTag("x")
        f.goToFolder("f")
        XCTAssertEqual(f.folderId, "f")
        XCTAssertEqual(f.tagPath, "")
        XCTAssertEqual(f.userTag, "")
        XCTAssertEqual(f.page, 0)

        f.goToTag("A/B")
        XCTAssertEqual(f.folderId, Folder.rootID)
        XCTAssertEqual(f.tagPath, "A/B")
    }

    func testHeaderTitles() {
        let f = makeFilters()
        f.setSearch("cats")
        XCTAssertEqual(f.headerTitle(folderName: "All"), "Searching for \"cats\" in All")
        f.toggleFavorites()
        XCTAssertEqual(f.headerTitle(folderName: "All"), "Searching for \"cats\" among favorites in All")
        f.clearSearch()
        XCTAssertEqual(f.headerTitle(folderName: "Reads"), "Favorites in Reads")
        f.goToTag("Tech")
        XCTAssertEqual(f.headerTitle(folderName: "All"), "Favorites in Tech")
        f.toggleFavorites()
        XCTAssertEqual(f.headerTitle(folderName: "All"), "Tech")
        f.goToUserTag("to-read")
        XCTAssertEqual(f.headerTitle(folderName: "All"), "to-read")
        // Notes & highlights (`areAnnotationsShowing`).
        f.resetAll()
        f.toggleAnnotations()
        XCTAssertEqual(f.headerTitle(folderName: "All"), "Notes & highlights")
        XCTAssertEqual(f.headerTitle(folderName: "Reads"), "Notes & highlights in Reads")
        f.toggleFavorites()
        XCTAssertEqual(f.headerTitle(folderName: "All"), "Favorites in All", "favorites win over the notes title, like the web")
    }

    func testPageContextQuery() {
        let f = makeFilters()
        f.goToFolder("f1")
        f.toggleAnnotations()
        XCTAssertEqual(f.query.pageContextQuery, ["folder": "f1", "annotated": "1"])
    }

    func testSidebarSectionPersistence() {
        let p = FilterPersistence(defaults: defaults)
        XCTAssertTrue(p.isSectionOpen("Auto Tags"))
        p.setSectionOpen("Auto Tags", false)
        XCTAssertFalse(p.isSectionOpen("Auto Tags"))
        XCTAssertTrue(p.isSectionOpen("Folders"))
    }
}
