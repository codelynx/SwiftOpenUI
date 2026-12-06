import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

// #5: a modifier on list content applies to each element on Web, as in
// SwiftUI: `ForEach(1..<5) { Text } .border(.red)` draws four borders.
// The DOM isn't available on macOS, so these check the descriptor tree and
// the child enumeration the renderer uses; the DOM is checked in Chrome.

final class WebModifierDistributionTests: XCTestCase {
    private let rows = ["Child 1", "Child 2", "Child 3", "Child 4"]

    /// The text of each Text below `node`, in order.
    private func texts(in node: WebDescriptorNode) -> [String] {
        if case .text(let text) = node.props { return [text.content] }
        return node.children.flatMap(texts(in:))
    }

    /// Each of `nodes` is a border around exactly one of `rows`.
    private func assertOneBorderPerRow(_ nodes: [WebDescriptorNode], rows: [String], line: UInt = #line) {
        XCTAssertEqual(nodes.map(\.kind), Array(repeating: .border, count: rows.count), line: line)
        XCTAssertEqual(nodes.map(texts(in:)), rows.map { [$0] }, line: line)
    }

    /// The issue's snippet.
    func testBorderedForEachInVStack() {
        let node = webDescribeView(VStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        assertOneBorderPerRow(node.children, rows: rows)
    }

    func testBorderedForEachInHStack() {
        let node = webDescribeView(HStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        assertOneBorderPerRow(node.children, rows: rows)
    }

    func testBorderedForEachAmongStatements() {
        let node = webDescribeView(VStack {
            Text("head")
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        })
        XCTAssertEqual(node.children.first?.kind, .text)
        assertOneBorderPerRow(Array(node.children.dropFirst()), rows: rows)
    }

    func testBorderedGroup() {
        let node = webDescribeView(VStack {
            Group {
                Text("Child 1")
                Text("Child 2")
            }.border(Color.red)
        })
        assertOneBorderPerRow(node.children, rows: ["Child 1", "Child 2"])
    }

    /// Rendered on its own, not as a container's child.
    func testBorderedForEachAtRoot() {
        let node = webDescribeView(ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red))
        assertOneBorderPerRow(node.children, rows: rows)
    }

    /// Nested modifiers wrap each element: border(frame(row)).
    func testFramedAndBorderedRows() {
        let node = webDescribeView(VStack {
            ForEach(1..<3) { i in Text("Child \(i)") }
                .frame(width: 120)
                .border(Color.red)
        })
        assertOneBorderPerRow(node.children, rows: ["Child 1", "Child 2"])
        XCTAssertEqual(node.children.map { $0.children.first?.kind }, [.frame, .frame])
    }

    /// A modifier over one view is unchanged.
    func testBorderedSingleView() {
        let node = webDescribeView(VStack { Text("only").border(Color.red) })
        assertOneBorderPerRow(node.children, rows: ["only"])
    }

    /// The renderer's flattening (Grid rows, Group) sees the elements.
    func testFlattenChildrenOfAModifiedList() {
        let flat = flattenChildren(ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red))
        XCTAssertEqual(flat.count, 4)
        XCTAssertTrue(flat.allSatisfy { $0 is BorderView<Text> })
        XCTAssertEqual(flattenChildren(Text("only").border(Color.red)).count, 1)
    }
}
