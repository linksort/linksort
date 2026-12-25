import XCTest
import LinksortKit
@testable import Linksort

final class GraphBuilderTests: XCTestCase {
    private let folders = Folder(id: Folder.rootID, name: "root", children: [
        Folder(id: "f1", name: "Work", children: [Folder(id: "f2", name: "Projects")]),
    ])

    private func labels(_ graph: Graph) -> [String] { graph.nodes.map(\.label) }
    private func edges(_ graph: Graph) -> [String] {
        graph.edges.map { "\(graph.nodes[$0.from].label) > \(graph.nodes[$0.to].label)" }
    }

    /// The graph of the web app: other links are left out, folders and
    /// personal tags don't count.
    func testAutoTagsMakeTheSameGraphAsOnTheWeb() {
        let tagged = Link(id: "a", url: "https://e.com/a", title: "A", folderId: "f1", userTags: ["later"],
                          tagPaths: ["Science", "Science/Physics"],
                          tagDetails: [TagDetail(name: "Physics", path: "/Science/Physics", confidence: 0.9)])
        let graph = GraphBuilder.build(from: [tagged, Link(id: "b", url: "https://e.com/b", title: "B", folderId: "f1")], folders: folders)
        XCTAssertEqual(labels(graph), ["A", "Science", "Physics", "None"])
        XCTAssertEqual(edges(graph), ["Science > A", "Physics > A", "Science > Physics"])
        XCTAssertEqual(graph.nodes[0].group, "Science")
        XCTAssertEqual(graph.nodes[0].linkId, "a")
    }

    func testWithoutAutoTagsFoldersAndPersonalTagsConnectTheLinks() {
        let graph = GraphBuilder.build(from: [
            Link(id: "a", url: "https://e.com/a", title: "A", folderId: "f1", userTags: ["later"]),
            Link(id: "b", url: "https://e.com/b", title: "B", folderId: "f2"),
            Link(id: "c", url: "https://e.com/c", title: "C", userTags: ["later"]),
            Link(id: "d", url: "https://e.com/d", title: "D"),
            Link(id: "e", url: "https://e.com/e", title: "E", folderId: "deleted"),
        ], folders: folders)
        XCTAssertEqual(labels(graph), ["A", "B", "C", "D", "E", "Work", "later", "Projects"])
        XCTAssertEqual(edges(graph), ["Work > A", "later > A", "Projects > B", "later > C", "Work > Projects"])
        XCTAssertEqual(graph.nodes[0].group, graph.nodes[1].group, "a subfolder has the color of its top-level folder")
        XCTAssertEqual(graph.nodes[3].group, "None")
        XCTAssertEqual(graph.nodes.prefix(5).map(\.linkId), ["a", "b", "c", "d", "e"])
    }

    /// `GraphView` shows an empty state for a graph without edges.
    func testNothingToConnectMakesNoEdges() {
        XCTAssertTrue(GraphBuilder.build(from: [Link(id: "a", url: "https://e.com/a")], folders: folders).edges.isEmpty)
    }
}
