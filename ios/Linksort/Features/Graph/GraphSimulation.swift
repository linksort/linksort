import Foundation
import CoreGraphics
import LinksortKit

/// A node in the graph of links and what they have in common
/// (`determineNodesAndEdges` in Graph.jsx).
struct GraphNode: Identifiable, Equatable {
    enum Shape { case dot, triangle }
    let id: String
    let label: String
    let shape: Shape
    let group: String
    /// True for link nodes (tappable → info panel).
    let linkId: String?
}

struct GraphEdge: Equatable {
    let from: Int
    let to: Int
}

struct Graph: Equatable {
    var nodes: [GraphNode]
    var edges: [GraphEdge]
}

enum GraphBuilder {
    /// Something links have in common, drawn as a triangle.
    private struct Topic {
        let id: String
        let label: String
        let group: String
        var parent: String?
    }

    /// Links with auto tags make the same graph as on the web: one dot per link
    /// with `tagPaths` (group = top-level segment of the highest-confidence
    /// tag), one triangle per unique tag path (+ a `None` node); edges tag→link
    /// and parent-tag→child-tag.
    ///
    /// When no link has auto tags, the graph connects the links through their
    /// folders and personal tags instead. It has no edges when there are none
    /// of those either.
    static func build(from links: [Link], folders: Folder) -> Graph {
        let tagged = links.filter { !$0.tagPaths.isEmpty }
        guard tagged.isEmpty else {
            var graph = build(from: tagged, topics: autoTags, group: \.primaryTagGroup)
            graph.nodes.append(GraphNode(id: "None", label: "None", shape: .triangle, group: "None", linkId: nil))
            return graph
        }
        let topics = { (link: Link) in folder(of: link, in: folders) + personalTags(of: link) }
        return build(from: links, topics: topics, group: { topics($0).first?.group ?? "None" })
    }

    private static func build(from links: [Link], topics: (Link) -> [Topic], group: (Link) -> String) -> Graph {
        var nodes: [GraphNode] = []
        var index: [String: Int] = [:]
        var topicOrder: [Topic] = []
        var topicSet = Set<String>()
        var rawEdges: [(String, String)] = []

        for link in links {
            for t in topics(link) {
                if topicSet.insert(t.id).inserted { topicOrder.append(t) }
                rawEdges.append((t.id, link.id))
            }
            index[link.id] = nodes.count
            nodes.append(GraphNode(id: link.id, label: link.displayTitle, shape: .dot, group: group(link), linkId: link.id))
        }

        for t in topicOrder {
            if let parent = t.parent { rawEdges.append((parent, t.id)) }
            index[t.id] = nodes.count
            nodes.append(GraphNode(id: t.id, label: t.label, shape: .triangle, group: t.group, linkId: nil))
        }

        let edges = rawEdges.compactMap { (a, b) -> GraphEdge? in
            guard let i = index[a], let j = index[b] else { return nil }
            return GraphEdge(from: i, to: j)
        }
        return Graph(nodes: nodes, edges: edges)
    }

    private static func autoTags(of link: Link) -> [Topic] {
        link.tagPaths.map { path in
            let split = path.split(separator: "/").map(String.init)
            return Topic(id: path, label: split.last ?? path, group: split.first ?? path,
                         parent: split.count > 1 ? split.dropLast().joined(separator: "/") : nil)
        }
    }

    /// The link's folder, colored like the top-level folder it is in.
    private static func folder(of link: Link, in folders: Folder) -> [Topic] {
        guard link.isInFolder, let folder = folders.find(id: link.folderId) else { return [] }
        let parent = folders.parent(of: folder.id).flatMap { $0.isRoot ? nil : $0 }
        var top = parent ?? folder
        while let next = folders.parent(of: top.id), !next.isRoot { top = next }
        return [Topic(id: "folder:\(folder.id)", label: folder.name, group: "folder:\(top.id)", parent: parent.map { "folder:\($0.id)" })]
    }

    private static func personalTags(of link: Link) -> [Topic] {
        link.userTags.map { Topic(id: "tag:\($0)", label: $0, group: "tag:\($0)") }
    }
}

/// A small force-directed layout (repulsion + springs + centering gravity) with
/// simulated-annealing cooling, good for a few hundred nodes at interactive rates.
final class GraphSimulation {
    private(set) var positions: [CGPoint]
    private var velocities: [CGPoint]
    let nodes: [GraphNode]
    let edges: [GraphEdge]
    private var adjacency: [[Int]]
    private(set) var alpha: Double = 1
    private let alphaDecay = 0.02
    private let alphaMin = 0.003
    private var pinned: Int?

    init(nodes: [GraphNode], edges: [GraphEdge]) {
        self.nodes = nodes
        self.edges = edges
        let n = nodes.count
        positions = (0..<n).map { i in
            let angle = Double(i) * 2.399963 // golden angle spiral
            let r = 12 * sqrt(Double(i) + 1)
            return CGPoint(x: cos(angle) * r, y: sin(angle) * r)
        }
        velocities = Array(repeating: .zero, count: n)
        adjacency = Array(repeating: [], count: n)
        for e in edges {
            adjacency[e.from].append(e.to)
            adjacency[e.to].append(e.from)
        }
    }

    var isStable: Bool { alpha < alphaMin }

    func reheat(_ a: Double = 0.3) { alpha = max(alpha, a) }

    func pin(_ index: Int?) { pinned = index }

    func move(_ index: Int, to point: CGPoint) {
        positions[index] = point
        velocities[index] = .zero
    }

    /// Advances the simulation one tick.
    func step() {
        guard !isStable, !nodes.isEmpty else { return }
        let n = nodes.count
        let repulsion = n > 100 ? 1500.0 : 700.0
        let springLength = 70.0
        let springK = 0.03
        let gravity = n > 100 ? 0.02 : 0.05
        let damping = 0.85

        var forces = Array(repeating: CGPoint.zero, count: n)

        // Repulsion (O(n²), fine for the sizes we render).
        for i in 0..<n {
            let pi = positions[i]
            for j in (i + 1)..<n {
                let pj = positions[j]
                var dx = pi.x - pj.x
                var dy = pi.y - pj.y
                var d2 = dx * dx + dy * dy
                if d2 < 0.01 { dx = Double.random(in: -0.5...0.5); dy = Double.random(in: -0.5...0.5); d2 = dx * dx + dy * dy + 0.01 }
                let f = repulsion / d2
                let fx = dx * f
                let fy = dy * f
                forces[i].x += fx; forces[i].y += fy
                forces[j].x -= fx; forces[j].y -= fy
            }
        }

        // Springs.
        for e in edges {
            let a = positions[e.from], b = positions[e.to]
            let dx = b.x - a.x, dy = b.y - a.y
            let d = max(sqrt(dx * dx + dy * dy), 0.01)
            let f = (d - springLength) * springK
            let fx = dx / d * f, fy = dy / d * f
            forces[e.from].x += fx; forces[e.from].y += fy
            forces[e.to].x -= fx; forces[e.to].y -= fy
        }

        // Gravity toward the origin and integration.
        for i in 0..<n {
            if i == pinned { continue }
            forces[i].x -= positions[i].x * gravity
            forces[i].y -= positions[i].y * gravity
            velocities[i].x = (velocities[i].x + forces[i].x * alpha) * damping
            velocities[i].y = (velocities[i].y + forces[i].y * alpha) * damping
            let maxV = 40.0
            velocities[i].x = max(-maxV, min(maxV, velocities[i].x))
            velocities[i].y = max(-maxV, min(maxV, velocities[i].y))
            positions[i].x += velocities[i].x
            positions[i].y += velocities[i].y
        }

        alpha += (0 - alpha) * alphaDecay
    }

    /// Bounding box of all node positions.
    var bounds: CGRect {
        guard let first = positions.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in positions {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Index of the nearest node within `radius` of `point` (graph coordinates).
    func hitTest(_ point: CGPoint, radius: CGFloat) -> Int? {
        var best: (Int, CGFloat)?
        for (i, p) in positions.enumerated() {
            let d = hypot(p.x - point.x, p.y - point.y)
            if d <= radius, best == nil || d < best!.1 { best = (i, d) }
        }
        return best?.0
    }
}

/// Stable per-group colors (vis-network assigns a palette per group).
/// `CLUSTER_COLORS` in `Graph.jsx`: one pastel per top-level tag from the
/// theme's 500-step ramps, assigned in a stable first-seen order so a given
/// tag keeps its color. The `None` group is always `#aaaaaa`.
enum GraphPalette {
    static let colors: [UInt32] = [
        0x78BBDD, // blue
        0xDA9EE7, // purple
        0xE7A0AC, // red
        0xCCB233, // yellow
        0x4DCC34, // green
        0xE1A688, // orange
        0x26C9AD, // cyan
        0xE69CCD, // pink
        0x35CC67, // teal
        0x80A9FF, // brand
    ]
    static let noneColor: UInt32 = 0xAAAAAA

    /// The color for a group given the stable list of groups (`None` excluded
    /// from the ramp so it doesn't consume a pastel).
    static func color(for group: String, groups: [String]) -> UInt32 {
        if group == "None" { return noneColor }
        let ramp = groups.filter { $0 != "None" }
        return colors[(ramp.firstIndex(of: group) ?? 0) % colors.count]
    }
}
