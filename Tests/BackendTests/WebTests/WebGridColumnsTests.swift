import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

// Follow-up to #250: an explicit-row Grid's columns are each as wide as their
// widest cell, as in SwiftUI. On Web that's `auto` column tracks (they were
// `1fr`, all equal). The DOM isn't available on macOS, so these check the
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
        XCTAssertEqual(webGridColumnCount(rows: rows(of: grid)), 2)
    }

    /// A spanning cell counts its span; the widest row sets the count.
    func testColumnCountCountsSpans() {
        let spanned = Grid {
            GridRow { Text("a"); Text("b") }
            GridRow { Text("a very wide spanning cell").gridCellColumns(2) }
        }
        XCTAssertEqual(webGridColumnCount(rows: rows(of: spanned)), 2)

        let uneven = Grid {
            GridRow { Text("a") }
            GridRow { Text("b").gridCellColumns(2); Text("c") }
        }
        XCTAssertEqual(webGridColumnCount(rows: rows(of: uneven)), 3)
    }

    /// Each column is sized by its content (`auto`), not shared equally
    /// (`1fr`); the grid doesn't stretch its columns to fill; cells are
    /// centered; the spacing is kept.
    func testColumnsAreSizedByTheirCells() {
        let style = webExplicitGridStyle(columns: 2, hSpacing: 12, vSpacing: 6)
        XCTAssertTrue(style.contains("grid-template-columns: repeat(2, auto);"), style)
        XCTAssertFalse(style.contains("1fr"), style)
        XCTAssertTrue(style.contains("justify-content: start;"), style)
        XCTAssertTrue(style.contains("justify-items: center;"), style)
        XCTAssertTrue(style.contains("align-items: center;"), style)
        XCTAssertTrue(style.contains("gap: 6px 12px;"), style)
    }
}
