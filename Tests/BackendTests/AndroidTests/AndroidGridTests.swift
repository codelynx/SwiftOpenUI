import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

// #256: Android renders Grid and GridRow (before, both crashed: no renderer,
// and their body is fatalError()). Swift's part is the node tree: a "grid"
// node of "gridrow" nodes, each a row of cells, a cell's span as a prop.
// Compose sizes and places the cells (RenderGrid; the column math is
// gridColumns in GridLayout.kt, tested by GridLayoutTest on the JVM).

final class AndroidGridTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    private func texts(_ row: RenderNode) -> [String?] {
        row.children.map { $0.props["content"] }
    }

    /// Explicit rows: one "gridrow" per GridRow, its cells in order. A bare
    /// `Grid { GridRow … }` has SwiftUI's default spacing (8, #257).
    func testExplicitRows() {
        let node = androidRenderView(Grid {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("y"); Text("z") }
        })
        XCTAssertEqual(node.type, "grid")
        XCTAssertEqual(node.props["hSpacing"], "8")
        XCTAssertEqual(node.props["vSpacing"], "8")
        XCTAssertEqual(node.children.map(\.type), ["gridrow", "gridrow"])
        XCTAssertEqual(node.children.map(texts), [["x", "longer label"], ["y", "z"]])
        XCTAssertNil(node.props["autoWrap"])
    }

    /// The spacing given, 0 included.
    func testSpacing() {
        let node = androidRenderView(Grid(horizontalSpacing: 1, verticalSpacing: 0) {
            GridRow { Text("a") }
        })
        XCTAssertEqual(node.props["hSpacing"], "1")
        XCTAssertEqual(node.props["vSpacing"], "0")
    }

    /// A Grid with a single GridRow is one row of its cells, not a row per
    /// cell (GridRow is a MultiChildView).
    func testSingleGridRowIsOneRow() {
        let node = androidRenderView(Grid {
            GridRow { Text("one"); Text("row") }
        })
        XCTAssertEqual(node.children.map(\.type), ["gridrow"])
        XCTAssertEqual(node.children.map(texts), [["one", "row"]])
    }

    /// Lists inside lists still make one row per GridRow, one cell per view.
    func testNestedListsAreRowsAndCells() {
        let rows = androidRenderView(Grid {
            ForEach([1, 2, 3], id: \.self) { i in
                GridRow { Text("a\(i)"); Text("b\(i)") }
                if i == 1 { GridRow { Text("c"); Text("d") } }
            }
        })
        XCTAssertEqual(rows.children.map(\.type), Array(repeating: "gridrow", count: 4))
        XCTAssertEqual(rows.children.map(texts), [["a1", "b1"], ["c", "d"], ["a2", "b2"], ["a3", "b3"]])
        let cells = androidRenderView(Grid {
            GridRow { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); if i == 1 { Text("b") } } }
        })
        XCTAssertEqual(cells.children.map(texts), [["a1", "b", "a2"]])
    }

    /// `.gridCellColumns(k)` marks its content's node with the span.
    func testSpans() {
        let node = androidRenderView(Grid {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("a much wider spanning cell").gridCellColumns(2) }
        })
        let spanned = node.children[1].children
        XCTAssertEqual(spanned.map(\.type), ["text"])
        XCTAssertEqual(spanned.map { $0.props["gridColumns"] }, ["2"])
        XCTAssertEqual(node.children[0].children.map { $0.props["gridColumns"] }, [nil, nil])
    }

    /// Auto-wrap: Swift groups the cells into rows of `columns`, the last
    /// row shorter.
    func testAutoWrapGroupsCellsIntoRows() {
        let node = androidRenderView(Grid(columns: 2, spacing: 4) {
            Text("a"); Text("much longer text")
            Text("long text here"); Text("b")
            Text("c")
        })
        XCTAssertEqual(node.props["hSpacing"], "4")
        XCTAssertEqual(node.children.map(\.type), ["gridrow", "gridrow", "gridrow"])
        XCTAssertEqual(node.children.map(texts), [["a", "much longer text"], ["long text here", "b"], ["c"]])
    }

    /// Fewer cells than `columns` make one row of them, as in core's
    /// computeGridLayout.
    func testAutoWrapWithFewerCellsThanColumns() {
        let node = androidRenderView(Grid(columns: 4) { Text("a"); Text("b") })
        XCTAssertEqual(node.children.map(texts), [["a", "b"]])
    }

    /// Rows and cells from a ForEach are each one row or cell, not a group.
    func testForEachRowsAndCells() {
        let node = androidRenderView(Grid {
            ForEach(0..<2, id: \.self) { r in
                GridRow {
                    ForEach(0..<3, id: \.self) { c in Text("\(r)\(c)") }
                }
            }
        })
        XCTAssertEqual(node.children.map(\.type), ["gridrow", "gridrow"])
        XCTAssertEqual(node.children.map(texts), [["00", "01", "02"], ["10", "11", "12"]])

        let auto = androidRenderView(Grid(columns: 2) {
            ForEach(0..<3, id: \.self) { Text("\($0)") }
        })
        XCTAssertEqual(auto.children.map(texts), [["0", "1"], ["2"]])
    }

    /// A child of an explicit-row Grid that isn't a GridRow is a row of its
    /// own (Compose spans it across the grid).
    func testNonRowChildIsItsOwnRow() {
        let node = androidRenderView(Grid {
            GridRow { Text("a"); Text("b") }
            Divider()
        })
        XCTAssertEqual(node.children.map(\.type), ["gridrow", "divider"])
    }

    /// Same-type cells each have their own identity.
    func testCellsHaveTheirOwnIdentity() {
        let node = androidRenderView(Grid {
            GridRow { Text("a"); Text("b") }
            GridRow { Text("c"); Text("d") }
        })
        let ids = node.children.flatMap { $0.children.map(\.id) }
        XCTAssertEqual(Set(ids).count, 4)
        XCTAssertFalse(ids.contains(0))
    }

    /// A GridRow outside a Grid is a Group, as in SwiftUI: a container's
    /// only content is its cells; among other views it's a "gridrow" node,
    /// which Compose draws as a Group.
    func testGridRowOutsideAGridIsAGroup() {
        let only = androidRenderView(VStack {
            GridRow { Text("a"); Text("b") }
        })
        XCTAssertEqual(only.children.map { $0.props["content"] }, ["a", "b"])

        let among = androidRenderView(VStack {
            Text("title")
            GridRow { Text("a"); Text("b") }
        })
        XCTAssertEqual(among.children.map(\.type), ["text", "gridrow"])
        XCTAssertEqual(texts(among.children[1]), ["a", "b"])
    }
}
