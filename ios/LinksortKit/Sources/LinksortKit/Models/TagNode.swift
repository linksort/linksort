import Foundation

/// A node in the user's auto-tag tree. The root node has path `"root"`.
/// Paths have no leading slash, e.g. `"Food & Drink/Cooking & Recipes"`.
public struct TagNode: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let rootPath = "root"

    public var name: String
    public var path: String
    public var count: Int
    public var children: [TagNode]

    public var id: String { path }

    public init(name: String, path: String, count: Int = 0, children: [TagNode] = []) {
        self.name = name
        self.path = path
        self.count = count
        self.children = children
    }

    enum CodingKeys: String, CodingKey { case name, path, count, children }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        children = try c.decodeIfPresent([TagNode].self, forKey: .children) ?? []
    }

    public static let root = TagNode(name: "root", path: rootPath)

    public func find(path target: String) -> TagNode? {
        if path == target { return self }
        for child in children {
            if let found = child.find(path: target) { return found }
        }
        return nil
    }
}

/// An auto tag assigned to a link, with the model's confidence.
/// Note: `path` carries a leading slash (`"/Food & Drink/Cooking & Recipes"`).
public struct TagDetail: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var confidence: Double

    public init(name: String, path: String, confidence: Double) {
        self.name = name
        self.path = path
        self.confidence = confidence
    }

    enum CodingKeys: String, CodingKey { case name, path, confidence }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
    }

    /// Path without the leading slash, suitable for the `tag` query filter.
    public var filterPath: String {
        path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    /// Display label used by the web app: `Parent -> Child`.
    public var displayLabel: String {
        filterPath.replacingOccurrences(of: "/", with: " -> ")
    }
}
