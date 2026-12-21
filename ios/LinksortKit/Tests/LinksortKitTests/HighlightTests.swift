import XCTest
import SwiftUI
@testable import LinksortKit

/// Highlights: model decoding, request encoding, card helpers and the pieces
/// the article view relies on.
final class HighlightTests: XCTestCase {
    func testDecodeLinkWithHighlights() throws {
        let json = """
        {"link":{"id":"l1","url":"https://a.b","annotation":"Note","isAnnotated":true,
          "highlights":[
            {"id":"h1","exact":"The filing was the thinking.","prefix":"let it go.","suffix":"Linksort","start":120,"end":148,"note":"Nice","createdAt":"2026-10-29T12:00:00Z","updatedAt":"2026-10-29T12:00:00Z"},
            {"id":"h2","exact":"one idea per card","note":""}
          ]}}
        """.data(using: .utf8)!
        let link = try APIClient.decoder.decode(LinkEnvelope.self, from: json).link
        XCTAssertEqual(link.highlights.count, 2)
        XCTAssertEqual(link.highlights[0].id, "h1")
        XCTAssertEqual(link.highlights[0].prefix, "let it go.")
        XCTAssertEqual(link.highlights[0].start, 120)
        XCTAssertTrue(link.highlights[0].hasNote)
        // The list projection only carries id/exact/note; the rest defaults.
        XCTAssertEqual(link.highlights[1].prefix, "")
        XCTAssertEqual(link.highlights[1].start, 0)
        XCTAssertFalse(link.highlights[1].hasNote)
        XCTAssertTrue(link.hasAnnotations)
        XCTAssertTrue(link.isAnnotated)
    }

    func testLinkWithoutHighlightsFieldDecodesToEmpty() throws {
        let json = #"{"link":{"id":"x","url":"https://a.b"}}"#.data(using: .utf8)!
        let link = try APIClient.decoder.decode(LinkEnvelope.self, from: json).link
        XCTAssertEqual(link.highlights, [])
        XCTAssertFalse(link.hasAnnotations)
        XCTAssertEqual(link.annotationSummary.count, 0)
        XCTAssertEqual(link.annotationSummary.label, "")
    }

    /// Port of `describeAnnotations()` in `LinkAnnotationIndicator.jsx`.
    func testAnnotationSummary() {
        var link = Link(id: "l", url: "https://a.b")
        link.highlights = [Highlight(id: "1", exact: "a"), Highlight(id: "2", exact: "b")]
        XCTAssertEqual(link.annotationSummary.count, 2)
        XCTAssertEqual(link.annotationSummary.label, "2 highlights")
        link.annotation = "note"
        XCTAssertEqual(link.annotationSummary.count, 3)
        XCTAssertEqual(link.annotationSummary.label, "2 highlights, 1 note")
        link.highlights = [Highlight(id: "1", exact: "a")]
        XCTAssertEqual(link.annotationSummary.label, "1 highlight, 1 note")
        link.highlights = []
        XCTAssertEqual(link.annotationSummary.label, "1 note")
    }

    func testHasArticle() {
        var link = Link(id: "l", url: "https://a.b")
        XCTAssertFalse(link.hasArticle)
        link.description = "d"
        XCTAssertTrue(link.hasArticle)
        XCTAssertFalse(link.hasCorpus)
        link.description = ""
        link.corpus = String(repeating: "<p>x</p>", count: 200)
        XCTAssertTrue(link.hasCorpus)
        XCTAssertTrue(link.hasArticle)
    }

    func testEncodeCreateHighlightRequestSendsEveryField() throws {
        let quote = HighlightQuote(exact: "x", prefix: "p", suffix: "s", start: 3, end: 4)
        let data = try APIClient.encoder.encode(CreateHighlightRequest(quote: quote))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["exact"] as? String, "x")
        XCTAssertEqual(obj["prefix"] as? String, "p")
        XCTAssertEqual(obj["suffix"] as? String, "s")
        XCTAssertEqual(obj["start"] as? Int, 3)
        XCTAssertEqual(obj["end"] as? Int, 4)
        XCTAssertEqual(obj["note"] as? String, "")

        let update = try APIClient.encoder.encode(UpdateHighlightRequest(note: "n"))
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: update) as? [String: String]), ["note": "n"])
    }

    func testHighlightEndpoints() async throws {
        let client = makeClient()
        defer { MockURLProtocol.reset() }
        let link = #"{"link":{"id":"l1","url":"https://a.b","highlights":[{"id":"h9","exact":"q","note":""}]}}"#
        MockURLProtocol.handler = { req in
            switch (req.httpMethod, req.url!.path) {
            case ("POST", "/api/links/l1/highlights"): return .init(status: 201, body: Data(link.utf8))
            case ("PATCH", "/api/links/l1/highlights/h9"): return .init(status: 200, body: Data(link.utf8))
            case ("DELETE", "/api/links/l1/highlights/h9"): return .init(status: 200, body: Data(link.utf8))
            default: return .init(status: 404, body: Data())
            }
        }
        let created = try await client.createHighlight(linkId: "l1", CreateHighlightRequest(exact: "q"))
        XCTAssertEqual(created.highlights.first?.id, "h9")
        XCTAssertEqual(MockURLProtocol.recorded.last?.bodyJSON?["exact"] as? String, "q")
        _ = try await client.updateHighlight(linkId: "l1", highlightId: "h9", UpdateHighlightRequest(note: "n"))
        XCTAssertEqual(MockURLProtocol.recorded.last?.bodyJSON?["note"] as? String, "n")
        let deleted = try await client.deleteHighlight(linkId: "l1", highlightId: "h9")
        XCTAssertEqual(deleted.id, "l1")
        XCTAssertEqual(MockURLProtocol.recorded.last?.httpMethod, "DELETE")
    }

    func testProseDocumentCanBeHighlightable() {
        let doc = HTMLUtilities.proseDocument(fragment: "<p>Hi</p>", highlightable: true)
        XCTAssertTrue(doc.contains("id=\"ls-article\""))
        XCTAssertTrue(doc.contains("mark.ls-highlight"))
        XCTAssertTrue(doc.contains("#FFF3B0"))
        let plain = HTMLUtilities.proseDocument(fragment: "Just text", highlightable: true, plain: true)
        XCTAssertTrue(plain.contains("class=\"plain\""))
        XCTAssertFalse(HTMLUtilities.proseDocument(fragment: "<p>Hi</p>").contains("ls-article"))
    }

    func testHighlightScriptExposesBridge() {
        // Sanity-check the embedded port: the bridge and the message handler it posts to.
        XCTAssertTrue(HighlightScript.source.contains("window.__ls = {"))
        XCTAssertTrue(HighlightScript.source.contains("messageHandlers.\(HighlightScript.messageHandlerName)"))
        for fn in ["apply:", "describeSelection:", "paintPending:", "setActive:", "flash:", "markRect:"] {
            XCTAssertTrue(HighlightScript.source.contains(fn), fn)
        }
        XCTAssertTrue(HighlightScript.source.contains("AFFIX_LENGTH = 64"))
    }

    func testSVGPathParsesArcs() {
        // The highlighter glyph uses elliptical arcs; they must produce geometry.
        let path = SVGPath.parse("M22 12l-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4")
        XCTAssertFalse(path.isEmpty)
        let box = path.boundingRect
        XCTAssertGreaterThan(box.width, 10)
        XCTAssertGreaterThan(box.height, 10)
        // Line-only path still parses as before.
        XCTAssertFalse(SVGPath.parse("M9 11L3 17v3h9l3-3").isEmpty)
    }

    func testShortDate() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 10; comps.day = 26; comps.hour = 12
        let date = Calendar(identifier: .gregorian).date(from: comps)!
        XCTAssertEqual(DateFormatting.shortDate(date, locale: Locale(identifier: "en_US")), "26 Oct 2026")
    }
}
