import Foundation

/// A passage of a link's article text that the user marked, with an optional
/// note (`model.Highlight`). Anchored by a text quote (`exact` plus up to 64
/// characters of `prefix`/`suffix` context) in the style of the W3C Web
/// Annotation TextQuoteSelector; `start`/`end` are offsets into the article's
/// whitespace-normalized text and only a hint.
///
/// List responses (`GET /api/links`) only carry `id`, `exact` and `note`; the
/// other fields default to empty.
public struct Highlight: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let maxPerLink = 200
    public static let maxExactLength = 2000
    public static let maxAffixLength = 64
    public static let maxNoteLength = 10000

    public var id: String
    public var exact: String
    public var prefix: String
    public var suffix: String
    public var start: Int
    public var end: Int
    public var note: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        exact: String,
        prefix: String = "",
        suffix: String = "",
        start: Int = 0,
        end: Int = 0,
        note: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.exact = exact
        self.prefix = prefix
        self.suffix = suffix
        self.start = start
        self.end = end
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, exact, prefix, suffix, start, end, note, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        exact = try c.decodeIfPresent(String.self, forKey: .exact) ?? ""
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        suffix = try c.decodeIfPresent(String.self, forKey: .suffix) ?? ""
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Int.self, forKey: .end) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
    }

    public var hasNote: Bool { !note.isEmpty }
}

/// The text quote describing a selection in the article, as produced by the
/// in-page `describeSelection()` (port of `utils/highlights.js`) and sent to
/// `POST /api/links/{id}/highlights`.
public struct HighlightQuote: Codable, Equatable, Sendable {
    public var exact: String
    public var prefix: String
    public var suffix: String
    public var start: Int
    public var end: Int

    public init(exact: String, prefix: String = "", suffix: String = "", start: Int = 0, end: Int = 0) {
        self.exact = exact
        self.prefix = prefix
        self.suffix = suffix
        self.start = start
        self.end = end
    }

    enum CodingKeys: String, CodingKey { case exact, prefix, suffix, start, end }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exact = try c.decodeIfPresent(String.self, forKey: .exact) ?? ""
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        suffix = try c.decodeIfPresent(String.self, forKey: .suffix) ?? ""
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Int.self, forKey: .end) ?? 0
    }
}
