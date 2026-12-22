import XCTest
@testable import LinksortKit

final class UtilitiesTests: XCTestCase {
    // MARK: Cover gradient hashing — values computed with the JS implementation.

    func testHashMatchesJavaScript() {
        // node: hash("abc", 1) etc. using the CoverImage.jsx implementation.
        XCTAssertEqual(CoverGradient.hash("", seed: 0), 0)
        XCTAssertEqual(CoverGradient.hash("a", seed: 0), 4_077_252_372)
        XCTAssertEqual(CoverGradient.hash("abc", seed: 1), 2_546_616_699)
        XCTAssertEqual(CoverGradient.hash("64f1b2c3d4e5f60718293a4b", seed: 2), 1_329_471_160)
        // Non-BMP characters are hashed as UTF-16 code units, like charCodeAt.
        XCTAssertEqual(CoverGradient.hash("🙂", seed: 3), 3_788_583_949)

        XCTAssertEqual(CoverGradient.spec(for: "l1"), .init(startIndex: 1, endIndex: 5, angleDegrees: 258))
        XCTAssertEqual(CoverGradient.spec(for: "64f1b2c3d4e5f60718293a4b"), .init(startIndex: 7, endIndex: 0, angleDegrees: 191))
    }

    func testSpecIsDeterministicAndAvoidsIdenticalStops() {
        for id in ["a", "b", "l1", "64f1b2c3d4e5f60718293a4b", "🙂"] {
            let s1 = CoverGradient.spec(for: id)
            let s2 = CoverGradient.spec(for: id)
            XCTAssertEqual(s1, s2)
            XCTAssertNotEqual(s1.startIndex, s1.endIndex)
            XCTAssertTrue((0..<360).contains(s1.angleDegrees))
            XCTAssertTrue((0..<CoverGradient.palette.count).contains(s1.startIndex))
        }
    }

    func testCSSAngleToUnitPoints() {
        let top = CoverGradient.unitPoints(forCSSAngle: 0)
        XCTAssertEqual(top.start.y, 1, accuracy: 0.0001)
        XCTAssertEqual(top.end.y, 0, accuracy: 0.0001)
        let right = CoverGradient.unitPoints(forCSSAngle: 90)
        XCTAssertEqual(right.start.x, 0, accuracy: 0.0001)
        XCTAssertEqual(right.end.x, 1, accuracy: 0.0001)
    }

    // MARK: Tags

    func testTagValidation() {
        XCTAssertTrue(TagValidation.isValid("recipes"))
        XCTAssertTrue(TagValidation.isValid("to-read"))
        XCTAssertTrue(TagValidation.isValid("a1-b2-c3"))
        XCTAssertFalse(TagValidation.isValid(""))
        XCTAssertFalse(TagValidation.isValid("-leading"))
        XCTAssertFalse(TagValidation.isValid("trailing-"))
        XCTAssertFalse(TagValidation.isValid("double--dash"))
        XCTAssertFalse(TagValidation.isValid("Upper"))
        XCTAssertFalse(TagValidation.isValid("has space"))
        XCTAssertFalse(TagValidation.isValid(String(repeating: "a", count: 65)))
        XCTAssertEqual(TagValidation.sanitizeInput("Hello World-1!"), "helloworld-1")
    }

    // MARK: Dates

    func testDateHeadings() {
        var comps = DateComponents()
        comps.year = 2024; comps.month = 9; comps.day = 3; comps.hour = 15; comps.minute = 42
        let tz = TimeZone(identifier: "UTC")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = cal.date(from: comps)!
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(DateFormatting.heading(date, locale: locale, timeZone: tz), "Tuesday 3 September")
        XCTAssertEqual(DateFormatting.atTimeOnDate(date, locale: locale, timeZone: tz), "3:42pm on 3 September 2024")
        XCTAssertEqual(DateFormatting.dayKey(date, calendar: cal), "2024-09-03")
    }

    func testRFC3339Parsing() {
        XCTAssertNotNil(DateParsing.parseRFC3339("2024-09-04T18:21:07Z"))
        XCTAssertNotNil(DateParsing.parseRFC3339("2024-09-04T18:21:07.123Z"))
        XCTAssertNotNil(DateParsing.parseRFC3339("2024-09-04T18:21:07.123456789Z"))
        XCTAssertNotNil(DateParsing.parseRFC3339("2024-09-04T18:21:07.5+02:00"))
        XCTAssertNil(DateParsing.parseRFC3339("yesterday"))
    }

    // MARK: URLs

    func testURLExtraction() {
        XCTAssertEqual(URLExtraction.firstWebURL(in: "https://example.com/a?b=c")?.absoluteString, "https://example.com/a?b=c")
        XCTAssertEqual(URLExtraction.firstWebURL(in: "Check this out: http://example.com/x and more")?.host, "example.com")
        XCTAssertNil(URLExtraction.firstWebURL(in: "no links here"))
        XCTAssertNil(URLExtraction.webURL(from: URL(string: "ftp://example.com")))
        XCTAssertNil(URLExtraction.webURL(from: URL(string: "safari-web-extension://abc/popover.html")))
        XCTAssertEqual(URLExtraction.httpsOnly("https://a.b/f.ico"), "https://a.b/f.ico")
        XCTAssertNil(URLExtraction.httpsOnly("http://a.b/f.ico"))
    }

    // MARK: HTML

    func testStripDocumentWrappers() {
        XCTAssertEqual(HTMLUtilities.stripDocumentWrappers("<html><head></head><body><p>x</p></body></html>"), "<p>x</p>")
        XCTAssertEqual(HTMLUtilities.plainText("<p>Hello&amp;<b>world</b></p>"), "Hello& world")
        XCTAssertTrue(HTMLUtilities.proseDocument(fragment: "<p>hi</p>", sansSerif: true).contains("class=\"prose prose-sans-serif\""))
    }

    // MARK: Folder helpers

    func testFolderTreeHelpers() {
        let essays = Folder(id: "e", name: "Essays")
        let longReads = Folder(id: "l", name: "Long Reads", children: [essays])
        let root = Folder(id: "root", name: "root", children: [longReads])
        XCTAssertEqual(root.resolveName(for: "root"), "All")
        XCTAssertEqual(root.resolveName(for: "e"), "Essays")
        XCTAssertEqual(root.resolveName(for: "missing", fallback: ""), "")
        XCTAssertEqual(root.parent(of: "e")?.id, "l")
        XCTAssertEqual(root.parent(of: "l")?.id, "root")
        XCTAssertNil(root.parent(of: "root"))
        XCTAssertTrue(longReads.contains(id: "e"))
        XCTAssertEqual(root.flattened.map(\.depth), [0, 1])
    }
}
