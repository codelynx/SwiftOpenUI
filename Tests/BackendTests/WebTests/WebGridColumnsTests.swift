import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

// Follow-up to #250: a Grid's columns are each as wide as their widest cell,
// as in SwiftUI and core's computeGridLayout, in both the explicit-row and the
// auto-wrap `Grid(columns:)` mode. On Web that's `auto` column tracks (they
// were `1fr`, all equal). The DOM isn't available on macOS, so these check the
// column count and the style; the column widths are measured in Chrome.

final class WebGridColumnsTests: XCTestCase {
    private func rows<V: View>(of grid: Grid<V>) -> [any View] {
        flattenChildren(grid.content)
    }

    /// The handoff's snippet: a bare `Grid { GridRow … }` is the explicit-row
    /// grid, with 2 columns.
    func testBareGridIsTheExplicitRowGrid() {
        let grid = Grid {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("y"); Text("z") }
        }
        XCTAssertTrue(grid.useExplicitRows)
        XCTAssertEqual(webGridColumnCount(of: grid.content), 2)
    }

    /// A spanning cell counts its span; the widest row sets the count.
    func testColumnCountCountsSpans() {
        let spanned = Grid {
            GridRow { Text("a"); Text("b") }
            GridRow { Text("a very wide spanning cell").gridCellColumns(2) }
        }
        XCTAssertEqual(webGridColumnCount(of: spanned.content), 2)

        let uneven = Grid {
            GridRow { Text("a") }
            GridRow { Text("b").gridCellColumns(2); Text("c") }
        }
        XCTAssertEqual(webGridColumnCount(of: uneven.content), 3)
    }

    /// Each column is sized by its content (`auto`), not shared equally
    /// (`1fr`); the grid doesn't stretch its columns to fill; cells are
    /// centered; the spacing is kept.
    func testColumnsAreSizedByTheirCells() {
        let style = webGridStyle(columns: 2, hSpacing: 12, vSpacing: 6)
        XCTAssertTrue(style.contains("grid-template-columns: repeat(2, auto);"), style)
        XCTAssertFalse(style.contains("1fr"), style)
        XCTAssertTrue(style.contains("justify-content: start;"), style)
        XCTAssertTrue(style.contains("justify-items: center;"), style)
        XCTAssertTrue(style.contains("align-items: center;"), style)
        XCTAssertTrue(style.contains("gap: 6px 12px;"), style)
    }

    /// An explicit-row grid's style: columns from its widest row, sized by
    /// their cells, with the default spacing (8, #257).
    func testExplicitRowGridStyle() {
        let grid = Grid {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("y"); Text("z") }
        }
        XCTAssertEqual(grid.webStyle, webGridStyle(columns: 2, hSpacing: 8, vSpacing: 8))
    }

    /// The auto-wrap `Grid(columns:)` sizes each column by its widest cell
    /// too (it was `repeat(n, 1fr)`), with the given column count.
    func testAutoWrapGridColumnsAreSizedByTheirCells() {
        let grid = Grid(columns: 2) {
            Text("a"); Text("much longer text")
            Text("long text here"); Text("b")
        }
        XCTAssertFalse(grid.useExplicitRows)
        XCTAssertEqual(grid.columns, 2)
        let style = grid.webStyle
        XCTAssertTrue(style.contains("grid-template-columns: repeat(2, auto);"), style)
        XCTAssertFalse(style.contains("1fr"), style)
        XCTAssertTrue(style.contains("justify-content: start;"), style)
        XCTAssertTrue(style.contains("justify-items: center;"), style)
        XCTAssertTrue(style.contains("align-items: center;"), style)
        XCTAssertTrue(style.contains("gap: 0px 0px;"), style)  // Grid(columns:)'s default is 0
    }

    /// The spacing given to an auto-wrap grid is kept, 0 included.
    func testAutoWrapGridKeepsItsSpacing() {
        XCTAssertTrue(Grid(columns: 3, spacing: 4) { Text("a") }.webStyle.contains("gap: 4px 4px;"))
        XCTAssertTrue(Grid(columns: 3, spacing: 0) { Text("a") }.webStyle.contains("gap: 0px 0px;"))
    }

    // #261: in an explicit-row Grid, a child that isn't a GridRow is one cell
    // spanning every column, as in SwiftUI. It was split into cells (an
    // HStack) and counted as a row, or put in column 0 (a Divider).

    /// The handoff's snippet: an HStack between two GridRows doesn't add
    /// columns: the grid has the GridRows' 2.
    func testFullWidthChildDoesNotChangeTheColumnCount() {
        let grid = Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { Text("a"); Text("longer label") }
            HStack(spacing: 0) { Text("p"); Text("q"); Text("r") }
            GridRow { Text("b"); Text("c") }
        }
        XCTAssertEqual(webGridColumnCount(of: grid.content), 2)
        XCTAssertEqual(grid.webStyle, webGridStyle(columns: 2, hSpacing: 4, vSpacing: 4))
    }

    /// The HStack is one element spanning every column, p and q in it: it
    /// isn't split into cells; a GridRow is.
    func testHStackIsOneCellSpanningEveryColumn() {
        let grid = Grid {
            GridRow { Text("a"); Text("longer label") }
            HStack(spacing: 0) { Text("p"); Text("q") }
        }
        let children = rows(of: grid)
        XCTAssertEqual(gridRowCells(of: children[0])?.count, 2)
        XCTAssertNil(gridRowCells(of: children[1]))
        XCTAssertEqual(webGridFullWidthColumn, "1 / -1")
    }

    /// A Divider between rows the same way.
    func testDividerSpansEveryColumn() {
        let grid = Grid {
            GridRow { Text("a"); Text("b"); Text("c") }
            Divider()
            GridRow { Text("d"); Text("e"); Text("f") }
        }
        let children = rows(of: grid)
        XCTAssertNil(gridRowCells(of: children[1]))
        XCTAssertEqual(webGridColumnCount(of: grid.content), 3)
    }

    /// A grid with only full-width children has 1 column.
    func testOnlyFullWidthChildrenMakeOneColumn() {
        let grid = Grid {
            HStack { Text("p"); Text("q"); Text("r") }
            Divider()
        }
        XCTAssertEqual(webGridColumnCount(of: grid.content), 1)
    }

    // MARK: - Identity

    /// Rows and cells take their elements' paths, so inserting one first, or
    /// an `if` before them, doesn't shift the others' state.
    func testRowsAndCellsAreIdentifiedByTheirElements() {
        func grid(_ ids: [Int], banner: Bool) -> Grid<some View> {
            Grid {
                if banner { Divider() }
                ForEach(ids, id: \.self) { i in
                    GridRow {
                        if banner { Text("new") }
                        Text("a\(i)").gridCellColumns(2)
                        ForEach(ids, id: \.self) { Text("\($0)") }
                    }
                }
            }
        }
        func paths(_ grid: Grid<some View>) -> (rows: [ViewPath], cells: [ViewPath]) {
            let rows = webGridRows(of: grid.content)
            return (rows.map(\.path), gridRowCells(of: rows.last!.view)!.map(\.path))
        }
        let before = paths(grid([1, 2], banner: false)), after = paths(grid([0, 1, 2], banner: true))
        XCTAssertEqual([before.rows.count, after.rows.count], [2, 4])
        XCTAssertEqual(Array(after.rows.suffix(2)), before.rows)
        XCTAssertEqual([before.cells.count, after.cells.count], [3, 5])
        XCTAssertEqual([after.cells[1], after.cells[3], after.cells[4]], before.cells)
        XCTAssertEqual(webGridColumnCount(of: grid([1, 2], banner: false).content), 4)
    }

    func testASingleGridRowIsOneRow() {
        let grid = Grid { GridRow { Text("a"); Text("b") } }
        let rows = webGridRows(of: grid.content)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(gridRowCells(of: rows[0].view)?.count, 2)
    }

    // MARK: - Lists inside lists

    private func layout<V: View>(_ grid: Grid<V>) -> [Int?] {
        webGridRows(of: grid.content).map { gridRowCells(of: $0.view)?.count }
    }

    /// A `ForEach` with two rows per element, or a row in an `if`, still
    /// makes a row of cells for each GridRow.
    func testNestedListsAreSplitIntoRows() {
        XCTAssertEqual(layout(Grid {
            ForEach([1, 2], id: \.self) { _ in GridRow { Text("a"); Text("b") }; Divider() }
        }), [2, nil, 2, nil])
        XCTAssertEqual(layout(Grid {
            ForEach([1, 2, 3], id: \.self) { i in if i != 2 { GridRow { Text("a"); Text("b") } } }
        }), [2, 2])
        XCTAssertEqual(layout(Grid {
            ForEach([1, 2], id: \.self) { i in if i == 1 { GridRow { Text("a"); Text("b") } } else { Text("c") } }
        }), [2, nil])
        let nested = Grid {
            ForEach([1, 2], id: \.self) { _ in ForEach([3, 4], id: \.self) { _ in GridRow { Text("a"); Text("b") } } }
        }
        XCTAssertEqual(layout(nested), [2, 2, 2, 2])
        XCTAssertTrue(nested.webStyle.contains("repeat(2, auto)"))
        XCTAssertEqual(Set(webGridRows(of: nested.content).map(\.path)).count, 4)
    }

    func testNestedListsAreSplitIntoCells() {
        XCTAssertEqual(layout(Grid {
            GridRow { Text("a"); ForEach([1, 2], id: \.self) { i in Text("b"); if i == 1 { Text("c") } } }
        }), [4])
        let grid = Grid(columns: 2) {
            ForEach([1, 2], id: \.self) { i in Text("a"); if i == 1 { Text("b") } }
        }
        let wrapped = webGridCells(of: grid.content)
        XCTAssertEqual(wrapped.count, 3)
        XCTAssertEqual(Set(wrapped.map(\.path)).count, 3)
    }
}

/// The column count and the style that rendering a grid gives it.
private func webGridColumnCount(of content: any View) -> Int {
    webGridColumnCount(cells: webGridRows(of: content).map(\.cells))
}

private extension Grid {
    var webStyle: String { webStyle(rows: useExplicitRows ? webGridRows(of: content) : []) }
}
