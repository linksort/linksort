import Foundation

/// A saved link.
public struct Link: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var userId: String
    public var createdAt: Date
    public var updatedAt: Date
    public var url: String
    public var title: String
    public var description: String
    public var favicon: String
    public var image: String
    public var site: String
    public var isFavorite: Bool
    public var folderId: String
    /// Personal tags.
    public var userTags: [String]
    /// Auto tags: every ancestor path, no leading slash.
    public var tagPaths: [String]
    /// Auto tags with confidence; paths have a leading slash.
    public var tagDetails: [TagDetail]
    public var annotation: String
    /// True when the link has a note or any highlights (server-computed).
    public var isAnnotated: Bool
    /// Passages the user highlighted in the article. List responses only carry
    /// `id`, `exact` and `note`.
    public var highlights: [Highlight]
    /// AI summary, HTML.
    public var summary: String
    public var isSummarized: Bool
    /// Extracted article text, HTML.
    public var corpus: String
    public var isArticle: Bool

    public init(
        id: String,
        userId: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        url: String,
        title: String = "",
        description: String = "",
        favicon: String = "",
        image: String = "",
        site: String = "",
        isFavorite: Bool = false,
        folderId: String = Folder.rootID,
        userTags: [String] = [],
        tagPaths: [String] = [],
        tagDetails: [TagDetail] = [],
        annotation: String = "",
        isAnnotated: Bool = false,
        highlights: [Highlight] = [],
        summary: String = "",
        isSummarized: Bool = false,
        corpus: String = "",
        isArticle: Bool = false
    ) {
        self.id = id
        self.userId = userId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.url = url
        self.title = title
        self.description = description
        self.favicon = favicon
        self.image = image
        self.site = site
        self.isFavorite = isFavorite
        self.folderId = folderId
        self.userTags = userTags
        self.tagPaths = tagPaths
        self.tagDetails = tagDetails
        self.annotation = annotation
        self.isAnnotated = isAnnotated
        self.highlights = highlights
        self.summary = summary
        self.isSummarized = isSummarized
        self.corpus = corpus
        self.isArticle = isArticle
    }

    enum CodingKeys: String, CodingKey {
        case id, userId, createdAt, updatedAt, url, title, description, favicon, image, site
        case isFavorite, folderId, userTags, tagPaths, tagDetails, annotation, isAnnotated, highlights
        case summary, isSummarized, corpus, isArticle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        favicon = try c.decodeIfPresent(String.self, forKey: .favicon) ?? ""
        image = try c.decodeIfPresent(String.self, forKey: .image) ?? ""
        site = try c.decodeIfPresent(String.self, forKey: .site) ?? ""
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        folderId = try c.decodeIfPresent(String.self, forKey: .folderId) ?? Folder.rootID
        userTags = try c.decodeIfPresent([String].self, forKey: .userTags) ?? []
        tagPaths = try c.decodeIfPresent([String].self, forKey: .tagPaths) ?? []
        tagDetails = try c.decodeIfPresent([TagDetail].self, forKey: .tagDetails) ?? []
        annotation = try c.decodeIfPresent(String.self, forKey: .annotation) ?? ""
        isAnnotated = try c.decodeIfPresent(Bool.self, forKey: .isAnnotated) ?? false
        highlights = try c.decodeIfPresent([Highlight].self, forKey: .highlights) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        isSummarized = try c.decodeIfPresent(Bool.self, forKey: .isSummarized) ?? false
        corpus = try c.decodeIfPresent(String.self, forKey: .corpus) ?? ""
        isArticle = try c.decodeIfPresent(Bool.self, forKey: .isArticle) ?? false
    }

    /// True when the link lives in a user folder (not root).
    public var isInFolder: Bool {
        folderId != Folder.rootID && !folderId.isEmpty
    }

    /// Display title: falls back to the URL when the title is empty.
    public var displayTitle: String {
        title.isEmpty ? url : title
    }

    /// `HasAnnotations()`: a note or at least one highlight.
    public var hasAnnotations: Bool {
        !annotation.isEmpty || !highlights.isEmpty
    }

    /// Port of `describeAnnotations()` (`LinkAnnotationIndicator.jsx`): the
    /// number of things written on the link (highlights + one for the note) and
    /// a label like "2 highlights, 1 note".
    public var annotationSummary: (count: Int, label: String) {
        let hasNote = !annotation.isEmpty
        var parts: [String] = []
        if !highlights.isEmpty {
            parts.append("\(highlights.count) highlight\(highlights.count == 1 ? "" : "s")")
        }
        if hasNote { parts.append("1 note") }
        return (highlights.count + (hasNote ? 1 : 0), parts.joined(separator: ", "))
    }

    /// Whether the detail page has article text to show (`hasArticle` in
    /// `LinkView.jsx`): a corpus over 1024 characters, or a description.
    public var hasCorpus: Bool { corpus.count > 1024 }
    public var hasArticle: Bool { hasCorpus || !description.isEmpty }

    /// The top-level segment of the highest-confidence auto tag, or "None".
    /// Mirrors `maxConfidence()` in Graph.jsx.
    public var primaryTagGroup: String {
        var best = TagDetail(name: "None", path: "/None", confidence: 0)
        for t in tagDetails where t.confidence > best.confidence { best = t }
        let segments = best.path.split(separator: "/", omittingEmptySubsequences: true)
        return segments.first.map(String.init) ?? "None"
    }
}
