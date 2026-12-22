import Foundation

/// Sort order for link lists. Matches the `sort` query parameter.
public enum LinkSortOrder: String, Codable, Sendable, CaseIterable {
    case newestFirst = "-1"
    case oldestFirst = "1"

    public var label: String {
        switch self {
        case .newestFirst: return "newest first"
        case .oldestFirst: return "oldest first"
        }
    }

    public var toggled: LinkSortOrder {
        self == .newestFirst ? .oldestFirst : .newestFirst
    }
}

/// Grouping option for link lists.
public enum GroupBy: String, Codable, Sendable, CaseIterable {
    case none
    case day

    public var next: GroupBy {
        let all = GroupBy.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

/// List view setting. Default is `tiles`.
public enum ViewSetting: String, Codable, Sendable, CaseIterable {
    case condensed
    case tall
    case tiles

    public var label: String {
        switch self {
        case .condensed: return "Condensed view"
        case .tall: return "Comfy view"
        case .tiles: return "Tiled view"
        }
    }
}

/// The set of query parameters that identify a link list. Mirrors react-query's
/// `["links", "list", filterParams]` key.
public struct LinkQuery: Hashable, Codable, Sendable {
    public static let defaultPageSize = 18
    public static let maxPageSize = 1000

    public var page: Int
    public var size: Int?
    public var sort: LinkSortOrder
    public var search: String
    public var favorite: Bool
    public var annotated: Bool
    public var folderId: String
    public var tagPath: String
    public var userTag: String

    public init(
        page: Int = 0,
        size: Int? = nil,
        sort: LinkSortOrder = .newestFirst,
        search: String = "",
        favorite: Bool = false,
        annotated: Bool = false,
        folderId: String = Folder.rootID,
        tagPath: String = "",
        userTag: String = ""
    ) {
        self.page = page
        self.size = size
        self.sort = sort
        self.search = search
        self.favorite = favorite
        self.annotated = annotated
        self.folderId = folderId
        self.tagPath = tagPath
        self.userTag = userTag
    }

    /// Builds the URL query items. Mirrors `queryString.stringify(filterParams)`
    /// in `hooks/links.js` (all params are always sent, like the web app).
    public var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "favorite", value: favorite ? "1" : "0"),
            URLQueryItem(name: "search", value: search),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "folder", value: folderId),
            URLQueryItem(name: "tag", value: tagPath),
            URLQueryItem(name: "usertag", value: userTag),
            URLQueryItem(name: "annotated", value: annotated ? "1" : "0"),
        ]
        if let size { items.append(URLQueryItem(name: "size", value: String(size))) }
        return items
    }

    /// Equivalent of the web's `pageContext.query` (only non-default values).
    public var pageContextQuery: [String: String] {
        var q: [String: String] = [:]
        if page != 0 { q["page"] = String(page) }
        if !search.isEmpty { q["search"] = search }
        if favorite { q["favorite"] = "1" }
        if annotated { q["annotated"] = "1" }
        if folderId != Folder.rootID { q["folder"] = folderId }
        if !tagPath.isEmpty { q["tag"] = tagPath }
        if !userTag.isEmpty { q["usertag"] = userTag }
        return q
    }

    /// The local-storage index used by the web app for per-context settings:
    /// `folderId + tagPath`.
    public var contextIndex: String { folderId + tagPath }
}
