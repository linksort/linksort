import Foundation

/// A folder in the user's folder tree. The root folder has id `"root"`.
public struct Folder: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let rootID = "root"

    public var id: String
    public var name: String
    public var children: [Folder]

    public init(id: String, name: String, children: [Folder] = []) {
        self.id = id
        self.name = name
        self.children = children
    }

    enum CodingKeys: String, CodingKey { case id, name, children }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        children = try c.decodeIfPresent([Folder].self, forKey: .children) ?? []
    }

    public static let root = Folder(id: rootID, name: "root")

    public var isRoot: Bool { id == Folder.rootID }

    /// Breadth-first search for a folder by id (includes self).
    public func find(id target: String) -> Folder? {
        var queue: [Folder] = [self]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if node.id == target { return node }
            queue.append(contentsOf: node.children)
        }
        return nil
    }

    /// Returns the parent of the folder with the given id, or nil if the target
    /// is the root or not found. Searches from self.
    public func parent(of target: String) -> Folder? {
        var queue: [Folder] = [self]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            if node.children.contains(where: { $0.id == target }) { return node }
            queue.append(contentsOf: node.children)
        }
        return nil
    }

    /// Whether `target` is this folder or one of its descendants.
    public func contains(id target: String) -> Bool {
        find(id: target) != nil
    }

    /// Resolves a folder name, mirroring `useFolders().resolveFolderName`.
    public func resolveName(for folderId: String, fallback: String = "All") -> String {
        if folderId == Folder.rootID { return "All" }
        return find(id: folderId)?.name ?? fallback
    }

    /// All folders flattened in depth-first order (excluding self).
    public var flattened: [(folder: Folder, depth: Int)] {
        var out: [(Folder, Int)] = []
        func walk(_ f: Folder, depth: Int) {
            for child in f.children {
                out.append((child, depth))
                walk(child, depth: depth + 1)
            }
        }
        walk(self, depth: 0)
        return out
    }
}
