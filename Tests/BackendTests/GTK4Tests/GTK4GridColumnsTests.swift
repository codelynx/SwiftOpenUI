import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Follow-up to #250: an explicit-row Grid sizes each column by its widest
/// cell, as in SwiftUI, on both GTK4 paths: the shared layout (a GtkFixed
/// placed by core's computeExplicitGridLayout) and the GtkGrid fallback
/// (used when a cell expands). Widths are border boxes in the grid's
/// coordinates, CSS border and padding included. Real mapped window.
final class GTK4GridColumnsTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private let spacing = 8

    // MARK: Shared path

    func testSharedPathColumnsSizedByWidestCell() throws {
        try withWindow(Grid(horizontalSpacing: spacing) {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("y"); Text("z") }
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkFixed", "not the shared path")
            let cells = try cellBounds(grid, count: 4)
            assertColumns(cells, columns: 2, rows: 2)
            XCTAssertLessThan(cells[0].width, cells[1].width, "column 0 isn't narrower than column 1")
        }
    }

    /// A spanning cell narrower than the columns it spans leaves them as
    /// their single-column cells make them.
    func testSharedPathSpanThatFitsDoesNotWidenColumns() throws {
        let natural = try columnWidths(of: Grid(horizontalSpacing: spacing) {
            GridRow { Text("x"); Text("longer label") }
        }, cells: 2)
        try withWindow(Grid(horizontalSpacing: spacing) {
            GridRow { Text("ab").gridCellColumns(2) }
            GridRow { Text("x"); Text("longer label") }
        }) { grid in
            let cells = try cellBounds(grid, count: 3)
            let span = cells[0]
            XCTAssertEqual(cells[1].width, natural[0], accuracy: 1, "column 0 widened")
            XCTAssertEqual(cells[2].width, natural[1], accuracy: 1, "column 1 widened")
            XCTAssertEqual(span.width, cells[1].width + Double(spacing) + cells[2].width, accuracy: 1,
                           "span doesn't cover its columns")
        }
    }

    /// A spanning cell wider than its columns widens them, equally, to fit.
    func testSharedPathWideSpanWidensColumnsEqually() throws {
        let natural = try columnWidths(of: Grid(horizontalSpacing: spacing) {
            GridRow { Text("a"); Text("bb") }
        }, cells: 2)
        let spanText = "a much wider spanning label"
        let spanNatural = try columnWidths(of: Grid(horizontalSpacing: spacing) {
            GridRow { Text(spanText) }
        }, cells: 1)[0]
        try withWindow(Grid(horizontalSpacing: spacing) {
            GridRow { Text(spanText).gridCellColumns(2) }
            GridRow { Text("a"); Text("bb") }
        }) { grid in
            let cells = try cellBounds(grid, count: 3)
            let grow0 = cells[1].width - natural[0]
            let grow1 = cells[2].width - natural[1]
            XCTAssertGreaterThan(grow0, 0, "columns not widened")
            XCTAssertEqual(grow0, grow1, accuracy: 1, "not widened equally")
            XCTAssertEqual(cells[1].width + Double(spacing) + cells[2].width, spanNatural, accuracy: 1,
                           "columns don't fit the span exactly")
            XCTAssertEqual(cells[0].width, spanNatural, accuracy: 1)
        }
    }

    /// `Grid { GridRow … }` with no arguments is the explicit-row grid.
    func testBareGridIsExplicitRowGrid() throws {
        try withWindow(Grid {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("y"); Text("z") }
        }) { grid in
            let cells = try cellBounds(grid, count: 4)
            // Core's default spacing: 8, as in SwiftUI.
            assertColumns(cells, columns: 2, rows: 2, spacing: 8)
            XCTAssertLessThan(cells[0].width, cells[1].width)
            XCTAssertGreaterThan(cells[2].y, cells[0].y, "second GridRow isn't a second row")
        }
    }

    // MARK: GtkGrid fallback

    /// A cell that expands forces the GtkGrid fallback. Its column takes
    /// the free width; the others are sized by their widest cell. Cells
    /// that don't expand keep their own width, centered in their column
    /// (#266), so a column is read from its widest cell.
    func testFallbackColumnsSizedByWidestCell() throws {
        try withWindow(Grid(horizontalSpacing: spacing) {
            GridRow { Text("x"); Text("longer label"); Text("fill").frame(maxWidth: .infinity) }
            GridRow { Text("y"); Text("z"); Text("w") }
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkGrid", "not the fallback")
            let cells = try cellBounds(grid, count: 6)
            let columns = assertCenteredColumns(cells, columns: 3, rows: 2)
            XCTAssertLessThan(columns[0].width, columns[1].width, "column 0 isn't narrower than column 1")
            // The shared path sizes each cell to its column: the first row
            // gives the natural column widths.
            let natural = Array(try columnWidths(of: Grid(horizontalSpacing: spacing) {
                GridRow { Text("x"); Text("longer label") }
                GridRow { Text("y"); Text("z") }
            }, cells: 4).prefix(2))
            XCTAssertEqual(columns[0].width, natural[0], accuracy: 1, "column 0 took free width")
            XCTAssertEqual(columns[1].width, natural[1], accuracy: 1, "column 1 took free width")
            XCTAssertGreaterThan(columns[2].width, columns[1].width, "the expanding column didn't take the free width")
            XCTAssertEqual(cells[2].width, columns[2].width, accuracy: 0.5, "the expanding cell doesn't fill its column")
        }
    }

    /// A Spacer cell forces the fallback too.
    func testFallbackWithSpacerColumnsSizedByWidestCell() throws {
        try withWindow(Grid(horizontalSpacing: spacing) {
            GridRow { Text("x"); Text("longer label"); Spacer() }
            GridRow { Text("y"); Text("z"); Text("w") }
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkGrid", "not the fallback")
            let cells = try cellBounds(grid, count: 6)
            let columns = assertCenteredColumns(cells, columns: 3, rows: 2)
            XCTAssertLessThan(columns[0].width, columns[1].width, "column 0 isn't narrower than column 1")
        }
    }

    // MARK: A child that isn't a GridRow (#261)

    /// A non-GridRow child is one row: a single cell spanning every
    /// column, not split into cells or rows even if it has children.
    func testNonGridRowChildIsOneFullWidthRow() throws {
        try withWindow(Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { Text("a"); Text("longer label") }
            HStack(spacing: 0) { Text("p"); Text("q") }
            GridRow { Text("b"); Text("c") }
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkFixed", "not the shared path")
            let cells = try cellBounds(grid, count: 5)
            let a = try label("a", in: grid), longer = try label("longer label", in: grid)
            let p = try label("p", in: grid), q = try label("q", in: grid), b = try label("b", in: grid)
            // p and q side by side, from column 0, q left of column 1.
            XCTAssertEqual(p.y, q.y, accuracy: 0.5, "p and q aren't in one row")
            XCTAssertEqual(p.x, cells[0].x, accuracy: 1, "the row doesn't start at column 0")
            XCTAssertEqual(q.x, p.x + p.width, accuracy: 1, "q isn't right after p")
            XCTAssertLessThan(q.x, longer.x, "q isn't left of column 1")
            // The row spans both columns.
            let gridWidth = cells[1].x + cells[1].width - cells[0].x
            XCTAssertEqual(cells[1].x, cells[0].x + cells[0].width + 4, accuracy: 1)
            XCTAssertEqual(cells[2].x, cells[0].x, accuracy: 0.5)
            XCTAssertEqual(cells[2].width, gridWidth, accuracy: 1, "the row doesn't span the grid")
            // Rows in order, and the GridRows' columns still line up.
            XCTAssertLessThan(a.y, p.y); XCTAssertLessThan(p.y, b.y)
            XCTAssertGreaterThanOrEqual(cells[2].y, cells[0].y + cells[0].height + 4 - 0.5, "rows overlap")
            XCTAssertGreaterThanOrEqual(cells[3].y, cells[2].y + cells[2].height + 4 - 0.5, "rows overlap")
            XCTAssertEqual(cells[3].x, cells[0].x, accuracy: 0.5)
            XCTAssertEqual(cells[4].x, cells[1].x, accuracy: 0.5)
            XCTAssertEqual(cells[3].width, cells[0].width, accuracy: 0.5)
            XCTAssertEqual(cells[4].width, cells[1].width, accuracy: 0.5)
        }
    }

    /// On the GtkGrid fallback, a Divider row spans the grid's width.
    func testFallbackDividerRowSpansGrid() throws {
        try withWindow(Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { Text("a"); Text("fill").frame(maxWidth: .infinity) }
            Divider()
            GridRow { Text("b"); Text("c") }
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkGrid", "not the fallback")
            let cells = try cellBounds(grid, count: 5)
            let divider = cells[2]
            XCTAssertEqual(divider.x, cells[0].x, accuracy: 0.5)
            XCTAssertEqual(divider.width, cells[1].x + cells[1].width - cells[0].x, accuracy: 1,
                           "the divider doesn't span both columns")
            XCTAssertEqual(divider.width, Double(gtk_widget_get_width(grid)), accuracy: 1,
                           "the divider doesn't span the grid's width")
            XCTAssertGreaterThan(divider.y, cells[0].y, "the divider isn't below the first row")
            XCTAssertGreaterThan(cells[3].y, divider.y, "the divider isn't above the last row")
            // Two columns, not three: b and c are centered in a's and
            // fill's columns (#266: cells keep their own width).
            XCTAssertEqual(cells[3].x + cells[3].width / 2, cells[0].x + cells[0].width / 2, accuracy: 1)
            XCTAssertEqual(cells[4].x + cells[4].width / 2, cells[1].x + cells[1].width / 2, accuracy: 1)
        }
    }

    // MARK: Auto-wrap `Grid(columns:)` (SwiftOpenUI only)

    /// The shared auto-wrap path (core's computeGridLayout) sizes each
    /// column by its widest cell.
    func testAutoWrapSharedPathColumnsSizedByWidestCell() throws {
        try withWindow(Grid(columns: 2, spacing: spacing) {
            Text("x"); Text("longer label")
            Text("y"); Text("z")
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkFixed", "not the shared path")
            let cells = try cellBounds(grid, count: 4)
            XCTAssertEqual(cells[3].x, cells[1].x, accuracy: 0.5, "column 1 doesn't line up")
            XCTAssertEqual(cells[1].x, cells[0].width + Double(spacing), accuracy: 1,
                           "column 0 isn't as wide as its widest cell")
        }
    }

    /// The auto-wrap fallback matches its shared path: not homogeneous. A
    /// narrow column stays narrow; the expanding one takes the free width.
    func testAutoWrapFallbackColumnsSizedByWidestCell() throws {
        try withWindow(Grid(columns: 2, spacing: spacing) {
            Text("x"); Text("longer label")
            Text("y"); Text("fill").frame(maxWidth: .infinity)
        }) { grid in
            XCTAssertEqual(typeName(grid), "GtkGrid", "not the fallback")
            let cells = try cellBounds(grid, count: 4)
            XCTAssertEqual(cells[3].x, cells[1].x, accuracy: 0.5, "column 1 doesn't line up")
            // Column 0 alone: "x" over "y".
            let natural = try columnWidths(of: Grid(horizontalSpacing: spacing) {
                GridRow { Text("x") }
                GridRow { Text("y") }
            }, cells: 2)
            XCTAssertEqual(cells[1].x, natural[0] + Double(spacing), accuracy: 1,
                           "column 0 took free width (homogeneous)")
            XCTAssertGreaterThan(cells[3].width, cells[0].width)
        }
    }

    // MARK: Helpers

    /// Cells of the same column share x and width; cells of the same row
    /// share y.
    private func assertColumns(_ cells: [Bounds], columns: Int, rows: Int, spacing: Int? = nil, line: UInt = #line) {
        let spacing = spacing ?? self.spacing
        for column in 0..<columns {
            for row in 1..<rows {
                let top = cells[column], cell = cells[row * columns + column]
                XCTAssertEqual(cell.x, top.x, accuracy: 0.5, "column \(column) doesn't line up", line: line)
                XCTAssertEqual(cell.width, top.width, accuracy: 0.5, "column \(column) widths differ", line: line)
            }
        }
        for row in 0..<rows {
            for column in 1..<columns {
                XCTAssertEqual(cells[row * columns + column].y, cells[row * columns].y, accuracy: 0.5,
                               "row \(row) doesn't line up", line: line)
            }
            for column in 1..<columns {
                let previous = cells[row * columns + column - 1], cell = cells[row * columns + column]
                XCTAssertEqual(cell.x, previous.x + previous.width + Double(spacing), accuracy: 1,
                               "row \(row): column \(column) not right after column \(column - 1)", line: line)
            }
        }
    }

    /// On the GtkGrid fallback, cells keep their own width, centered in
    /// their column, so a column is its widest cell. Cells of a column share
    /// a center, cells of a row share y, and each column starts `spacing`
    /// after the one before. Returns the columns.
    @discardableResult
    private func assertCenteredColumns(_ cells: [Bounds], columns: Int, rows: Int, spacing: Int? = nil,
                                       line: UInt = #line) -> [Bounds] {
        let spacing = spacing ?? self.spacing
        var result: [Bounds] = []
        for column in 0..<columns {
            let members = (0..<rows).map { cells[$0 * columns + column] }
            let widest = members.max { $0.width < $1.width }!
            result.append(widest)
            for cell in members {
                XCTAssertEqual(cell.x + cell.width / 2, widest.x + widest.width / 2, accuracy: 1,
                               "column \(column) isn't centered", line: line)
            }
        }
        for row in 0..<rows {
            for column in 1..<columns {
                XCTAssertEqual(cells[row * columns + column].y, cells[row * columns].y, accuracy: 0.5,
                               "row \(row) doesn't line up", line: line)
            }
        }
        for column in 1..<columns {
            XCTAssertEqual(result[column].x, result[column - 1].x + result[column - 1].width + Double(spacing),
                           accuracy: 1, "column \(column) not right after column \(column - 1)", line: line)
        }
        return result
    }

    /// The widths of the first `cells` cells of `view`, rendered on its own.
    private func columnWidths<V: View>(of view: V, cells: Int) throws -> [Double] {
        var widths: [Double] = []
        try withWindow(view) { grid in widths = try cellBounds(grid, count: cells).map(\.width) }
        return widths
    }
}

// MARK: - Widget helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct Bounds {
    let x, y, width, height: Double
}

/// The grid's cells, in row order: its children's border boxes in its
/// coordinates.
private func cellBounds(_ grid: Widget, count: Int) throws -> [Bounds] {
    var cells: [Bounds] = []
    var child = gtk_widget_get_first_child(grid)
    while let c = child {
        var rect = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(c, grid, &rect), 0)
        cells.append(Bounds(x: Double(rect.origin.x), y: Double(rect.origin.y),
                            width: Double(rect.size.width), height: Double(rect.size.height)))
        child = gtk_widget_get_next_sibling(c)
    }
    guard cells.count == count else {
        throw GridTestError("expected \(count) cells, found \(cells.count)")
    }
    return cells
}

private struct GridTestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// The border box, in the grid's coordinates, of the label showing `text`.
private func label(_ text: String, in grid: Widget) throws -> Bounds {
    func find(_ w: Widget) -> Widget? {
        if gtk_swift_is_label(w) != 0, let t = gtk_label_get_text(OpaquePointer(w)),
           String(cString: t) == text { return w }
        var child = gtk_widget_get_first_child(w)
        while let c = child {
            if let found = find(c) { return found }
            child = gtk_widget_get_next_sibling(c)
        }
        return nil
    }
    guard let w = find(grid) else { throw GridTestError("no label \"\(text)\"") }
    var rect = graphene_rect_t()
    XCTAssertNotEqual(gtk_widget_compute_bounds(w, grid, &rect), 0)
    return Bounds(x: Double(rect.origin.x), y: Double(rect.origin.y),
                  width: Double(rect.size.width), height: Double(rect.size.height))
}

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

private func withWindow<V: View>(_ view: V, _ body: (Widget) throws -> Void) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 500, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    defer {
        gtk_window_destroy(windowPointer(window))
        spin()
    }
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        throw XCTSkip("window never allocated (no compositor?)")
    }
    spin()
    try body(content)
}

private func spin() {
    let end = Date().addingTimeInterval(0.3)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}
