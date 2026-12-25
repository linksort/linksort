import SwiftUI
import LinksortKit

/// `Graph.jsx`: an interactive force-directed graph of links and their auto tags
/// (or folders and personal tags, see `GraphBuilder`), rendered natively with
/// `Canvas`. Pan/zoom with gestures; tap a link node to select it in the info
/// panel.
struct GraphView: View {
    @Environment(Store.self) private var store
    @Environment(FilterState.self) private var filters
    @Environment(Router.self) private var router

    @State private var selectedLinkId: String = ""
    @State private var visitURL: URL?
    @State private var retry = 0

    private var query: LinkQuery {
        var q = filters.query
        q.size = LinkQuery.maxPageSize
        return q
    }

    var body: some View {
        Group {
            let status = store.status(for: query)
            if let error = status.error, store.links(for: query) == nil {
                ErrorScreen(error: error) { retry += 1 }
            } else if let links = store.links(for: query) {
                let graph = GraphBuilder.build(from: links, folders: store.folderTree)
                if links.isEmpty, !status.isLoading {
                    NullScreen()
                } else if graph.edges.isEmpty {
                    NullScreen(isGraphWithoutEdges: true)
                } else {
                    GraphCanvas(graph: graph, selectedLinkId: $selectedLinkId)
                        .overlay(alignment: .topTrailing) {
                            GraphInfoPanel(linkId: selectedLinkId, onVisit: { visitURL = $0 })
                                .padding(8)
                        }
                        .overlay(alignment: .bottomLeading) {
                            Text("Pinch to zoom · drag to pan · tap a dot to select")
                                .font(.lsXs)
                                .foregroundStyle(Theme.Colors.gray600)
                                .padding(8)
                        }
                }
            } else {
                LoadingScreen()
            }
        }
        .background(Color.white)
        .task(id: query) { await store.fetchLinks(query, force: store.isStale(query)) }
        .onChange(of: store.isStale(query)) { _, isStale in
            // Something was saved or removed while the graph is on screen.
            if isStale { Task { await store.fetchLinks(query, force: true) } }
        }
        .task(id: retry) { if retry > 0 { await store.fetchLinks(query, force: true) } }
        .visitLink($visitURL)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("graph")
    }
}

/// Canvas + simulation + gestures.
struct GraphCanvas: View {
    let graph: Graph
    @Binding var selectedLinkId: String

    @State private var simulation: GraphSimulation
    @State private var groups: [String]
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var didFit = false
    @State private var tick = 0
    @State private var draggingNode: Int?

    init(graph: Graph, selectedLinkId: Binding<String>) {
        self.graph = graph
        _selectedLinkId = selectedLinkId
        _simulation = State(initialValue: GraphSimulation(nodes: graph.nodes, edges: graph.edges))
        _groups = State(initialValue: GraphCanvas.groups(in: graph))
    }

    private static func groups(in graph: Graph) -> [String] {
        var seen: [String] = []
        for n in graph.nodes where !seen.contains(n.group) { seen.append(n.group) }
        return seen
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                _ = tick // redraw on every simulation tick
                draw(in: &context, size: size)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(in: geo.size))
            .simultaneousGesture(magnifyGesture)
            .onTapGesture { location in handleTap(location, in: geo.size) }
            .onAppear { fitIfNeeded(in: geo.size) }
            .task {
                // Drive the simulation at ~60Hz; idle cheaply once it has cooled.
                while !Task.isCancelled {
                    if !simulation.isStable || draggingNode != nil {
                        simulation.step()
                        tick &+= 1
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            .onChange(of: graph) { _, graph in
                simulation = GraphSimulation(nodes: graph.nodes, edges: graph.edges)
                groups = GraphCanvas.groups(in: graph)
                draggingNode = nil
                didFit = false
                fitIfNeeded(in: geo.size)
            }
        }
        .background(Color.white)
        .accessibilityLabel("Graph of \(graph.nodes.filter { $0.linkId != nil }.count) links")
        .accessibilityHint("Tap a dot to select a link")
    }

    // MARK: Coordinate transforms

    private func toScreen(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: p.x * scale + size.width / 2 + offset.width, y: p.y * scale + size.height / 2 + offset.height)
    }

    private func toGraph(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: (p.x - size.width / 2 - offset.width) / scale, y: (p.y - size.height / 2 - offset.height) / scale)
    }

    private func fitIfNeeded(in size: CGSize) {
        guard !didFit, size.width > 0 else { return }
        didFit = true
        // Pre-run the simulation a bit so the first frame already looks laid out.
        for _ in 0..<60 { simulation.step() }
        let b = simulation.bounds.insetBy(dx: -110, dy: -90)
        guard b.width > 0, b.height > 0 else { return }
        scale = min(size.width / b.width, size.height / b.height, 2)
        baseScale = scale
        offset = CGSize(width: -b.midX * scale, height: -b.midY * scale)
        baseOffset = offset
    }

    // MARK: Gestures

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if draggingNode == nil, value.translation == .zero || abs(value.translation.width) + abs(value.translation.height) < 4 {
                    // Decide whether we grabbed a node at the start of the drag.
                    if let idx = simulation.hitTest(toGraph(value.startLocation, size: size), radius: 14 / scale) {
                        draggingNode = idx
                        simulation.pin(idx)
                        simulation.reheat()
                    }
                }
                if let idx = draggingNode {
                    simulation.move(idx, to: toGraph(value.location, size: size))
                    simulation.reheat(0.1)
                } else {
                    offset = CGSize(width: baseOffset.width + value.translation.width, height: baseOffset.height + value.translation.height)
                }
            }
            .onEnded { _ in
                if draggingNode != nil {
                    simulation.pin(nil)
                    draggingNode = nil
                } else {
                    baseOffset = offset
                }
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(baseScale * value.magnification, 0.15), 6)
            }
            .onEnded { _ in baseScale = scale }
    }

    private func handleTap(_ location: CGPoint, in size: CGSize) {
        let p = toGraph(location, size: size)
        if let idx = simulation.hitTest(p, radius: 16 / scale), let linkId = simulation.nodes[idx].linkId {
            selectedLinkId = linkId
        }
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let positions = simulation.positions
        let nodes = simulation.nodes

        // Edges: 1px at 45% opacity, inheriting the source node's color.
        for e in simulation.edges {
            let a = toScreen(positions[e.from], size: size)
            let b = toScreen(positions[e.to], size: size)
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            let color = Color(hex: GraphPalette.color(for: nodes[e.from].group, groups: groups))
            context.stroke(path, with: .color(color.opacity(0.45)), lineWidth: 1)
        }

        let showLabels = scale > 0.45
        for (i, node) in nodes.enumerated() {
            let p = toScreen(positions[i], size: size)
            guard p.x > -40, p.y > -40, p.x < size.width + 40, p.y < size.height + 40 else { continue }
            let color = Color(hex: GraphPalette.color(for: node.group, groups: groups))
            let isSelected = node.linkId != nil && node.linkId == selectedLinkId
            // vis scaling min 8 / max 24: links are the small dots, tags the larger triangles.
            let r: CGFloat = (node.shape == .dot ? 8 : 11) * max(min(scale, 1.5), 0.6)
            var shape = Path()
            switch node.shape {
            case .dot:
                shape.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            case .triangle:
                shape.move(to: CGPoint(x: p.x, y: p.y - r))
                shape.addLine(to: CGPoint(x: p.x + r * 0.95, y: p.y + r * 0.6))
                shape.addLine(to: CGPoint(x: p.x - r * 0.95, y: p.y + r * 0.6))
                shape.closeSubpath()
            }
            // No node strokes; a 2px Linksort Blue border only on the selected node.
            context.fill(shape, with: .color(color))
            if isSelected {
                context.stroke(shape, with: .color(Theme.Colors.brand500), lineWidth: 2)
            }
            if showLabels || isSelected || node.shape == .triangle {
                let label = node.label.count > 28 ? String(node.label.prefix(27)) + "…" : node.label
                let text = Text(label).font(.inter(13)).foregroundColor(Theme.Colors.gray700)
                context.draw(context.resolve(text), at: CGPoint(x: p.x, y: p.y + r + 10), anchor: .center)
            }
        }
    }
}

/// `GraphInfoPanel.jsx`: 18rem card with the selected link's details.
struct GraphInfoPanel: View {
    let linkId: String
    let onVisit: (URL) -> Void

    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        panel {
            if linkId.isEmpty {
                Text("Choose a link to view its details.").font(.lsBody).foregroundStyle(Theme.Colors.gray800)
            } else if let link = store.link(id: linkId) {
                VStack(alignment: .leading, spacing: 12) {
                    if !link.image.isEmpty, sizeClass == .regular {
                        CoverImageView(link: link, showSkeletonFallback: true)
                            .frame(height: 128)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.Colors.gray100, lineWidth: 1))
                    }
                    Text(link.displayTitle).font(.lsBodySemibold).foregroundStyle(Theme.Colors.gray800).lineLimit(3)
                    if sizeClass == .regular, !link.description.isEmpty {
                        Text(String(link.description.prefix(256))).font(.lsSm).foregroundStyle(Theme.Colors.gray800)
                    }
                    HStack(spacing: 8) {
                        FaviconView(favicon: link.favicon)
                        Text(link.site).font(.lsSm).foregroundStyle(Theme.Colors.gray800).lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Button { router.showLink(link.id) } label: { LSLabel(title: "View", systemImage: "eye") }
                            .buttonStyle(.ls(.solid, fullWidth: true))
                        Button {
                            if let url = URLExtraction.webURL(from: URL(string: link.url)) { onVisit(url) }
                        } label: { LSLabel(title: "Visit", systemImage: "arrow.up.right.square") }
                            .buttonStyle(.ls(.solid, fullWidth: true))
                    }
                }
            } else if let error = store.status(forLink: linkId).error {
                Text(error.message).font(.lsSm).foregroundStyle(Theme.Colors.red800)
            } else {
                Text("Loading...").font(.lsBody).foregroundStyle(Theme.Colors.gray800)
            }
        }
        .task(id: linkId) {
            if !linkId.isEmpty { await store.fetchLink(id: linkId) }
        }
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading) { content() }
            .padding(8)
            .frame(width: min(288, UIScreen.main.bounds.width - 32), alignment: .leading)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray100, lineWidth: 1))
            .lsShadowSm()
    }
}
