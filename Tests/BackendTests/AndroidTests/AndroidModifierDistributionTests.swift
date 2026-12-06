import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

// #5: a modifier on list content applies to each element on Android, as in
// SwiftUI: `ForEach(1..<5) { Text } .border(.red)` draws four borders.

final class AndroidModifierDistributionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    private let rows = ["Child 1", "Child 2", "Child 3", "Child 4"]

    /// Every node in `node`'s tree, `node` first.
    private func allNodes(_ node: RenderNode) -> [RenderNode] {
        [node] + node.children.flatMap(allNodes)
    }

    /// The text of each Text below `node`, in order.
    private func texts(in node: RenderNode) -> [String] {
        allNodes(node).filter { $0.type == "text" }.compactMap { $0.props["content"] }
    }

    /// Each border node in `root` surrounds exactly one of `rows`, in order.
    private func assertOneBorderPerRow(_ root: RenderNode, rows: [String], line: UInt = #line) {
        let borders = allNodes(root).filter { $0.type == "border" }
        XCTAssertEqual(borders.map(texts(in:)), rows.map { [$0] }, line: line)
    }

    /// The issue's snippet.
    func testBorderedForEachInVStack() {
        let root = androidRenderView(VStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        assertOneBorderPerRow(root, rows: rows)
        XCTAssertEqual(root.children.count, 4, "the stack lays out each bordered row")
    }

    func testBorderedForEachInHStack() {
        let root = androidRenderView(HStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        assertOneBorderPerRow(root, rows: rows)
        XCTAssertEqual(root.children.count, 4)
    }

    func testBorderedForEachInList() {
        let root = androidRenderView(List {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        assertOneBorderPerRow(root, rows: rows)
    }

    func testBorderedForEachAmongStatements() {
        let root = androidRenderView(VStack {
            Text("head")
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        assertOneBorderPerRow(root, rows: rows)
        XCTAssertEqual(root.children.first?.type, "text")
    }

    func testBorderedGroup() {
        let root = androidRenderView(VStack {
            Group {
                Text("Child 1")
                Text("Child 2")
            }.border(Color.red)
        })
        assertOneBorderPerRow(root, rows: ["Child 1", "Child 2"])
    }

    /// Rendered on its own, not as a container's child.
    func testBorderedForEachAtRoot() {
        let root = androidRenderView(ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red))
        XCTAssertEqual(root.type, "group")
        assertOneBorderPerRow(root, rows: rows)
    }

    /// Nested modifiers wrap each element: border(frame(row)).
    func testFramedAndBorderedRows() {
        let root = androidRenderView(VStack {
            ForEach(1..<3) { i in Text("Child \(i)") }
                .frame(width: 120)
                .border(Color.red)
        })
        assertOneBorderPerRow(root, rows: ["Child 1", "Child 2"])
        let frames = allNodes(root).filter { $0.type == "frame" }
        XCTAssertEqual(frames.map { $0.props["width"] }, ["120.0", "120.0"])
    }

    /// A modifier over one view is unchanged.
    func testBorderedSingleView() {
        let root = androidRenderView(VStack { Text("only").border(Color.red) })
        assertOneBorderPerRow(root, rows: ["only"])
    }

    /// Each bordered row gets its own node id, stable across renders.
    func testRowNodeIdsAreDistinctAndStable() {
        func render() -> [Int64] {
            androidBeginRenderPass()
            return androidRenderView(VStack {
                ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red)
            }).children.map(\.id)
        }
        let first = render()
        XCTAssertEqual(Set(first).count, 4)
        XCTAssertEqual(render(), first)
    }
}
