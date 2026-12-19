import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

// #266: in SwiftUI, a full-width Grid row that is flexible horizontally (a
// Divider, a Color with only a height) makes the grid take the width it's
// offered. The extra width is split equally across the columns, and cells
// keep their own width, centered in their columns (report 90, part B).
// Real mapped window; checks rules, not font-dependent numbers.
final class GTK4GridFlexibleRowTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private let windowWidth = 500

    // MARK: Cases (report 90, part B)

    private func b1() -> some View {
        VStack {
            Grid {
                GridRow { Text("a"); Text("longer label") }
                Divider()
                GridRow { Text("b"); Text("c") }
            }
            Spacer()
        }
    }

    private func b2() -> some View {
        VStack {
            Grid {
                GridRow { Text("a"); Text("longer label") }
                GridRow { Text("b"); Text("c") }
            }
            Spacer()
        }
    }

    private func b3() -> some View {
        VStack {
            Grid {
                GridRow { Text("a"); Text("longer label") }
                Color.red.frame(height: 4)
                GridRow { Text("b"); Text("c") }
            }
            Spacer()
        }
    }

    private func b5() -> some View {
        VStack {
            HStack {
                Grid {
                    GridRow { Text("a"); Text("longer label") }
                    Divider()
                    GridRow { Text("b"); Text("c") }
                }
                Text("side")
            }
            Spacer()
        }
    }

    // MARK: Tests

    func testDividerRowWidensGridToOfferedWidth() throws {
        let natural = try measure(b2(), name: "B2")
        try withWindow(b1()) { root in
            let m = try Measure(root, name: "B1")
            XCTAssertEqual(m.grid.x, 0, accuracy: 1, "the grid doesn't start at the leading edge")
            XCTAssertEqual(m.grid.width, Double(windowWidth), accuracy: 1, "the grid doesn't take the offered width")
            assertEqualSplit(m, natural: natural)
            assertCentered(m, natural: natural)
            let divider = try XCTUnwrap(m.fullWidthRow)
            XCTAssertEqual(divider.x, 0, accuracy: 1, "the divider doesn't start at the grid's edge")
            XCTAssertEqual(divider.width, m.grid.width, accuracy: 1, "the divider doesn't span the grid")
        }
    }

    func testColorRowWidensGridToOfferedWidth() throws {
        let natural = try measure(b2(), name: "B2")
        try withWindow(b3()) { root in
            let m = try Measure(root, name: "B3")
            XCTAssertEqual(m.grid.width, Double(windowWidth), accuracy: 1, "the grid doesn't take the offered width")
            assertEqualSplit(m, natural: natural)
            assertCentered(m, natural: natural)
            let color = try XCTUnwrap(m.fullWidthRow)
            XCTAssertEqual(color.width, m.grid.width, accuracy: 1, "the color row doesn't span the grid")
        }
    }

    func testNoFlexibleRowKeepsNaturalWidth() throws {
        try withWindow(b2()) { root in
            let m = try Measure(root, name: "B2")
            let n = naturalColumns(m)
            XCTAssertEqual(m.grid.width, n[0] + 8 + n[1], accuracy: 1, "the grid isn't its cells' width")
            XCTAssertLessThan(m.grid.width, Double(windowWidth) / 2, "the grid widened")
        }
    }

    func testDividerRowInHStackTakesTheRest() throws {
        let natural = try measure(b2(), name: "B2")
        try withWindow(b5()) { root in
            let m = try Measure(root, name: "B5")
            let side = try bounds(label("side", in: root), in: root)
            XCTAssertEqual(m.grid.x, 0, accuracy: 1)
            // The grid takes what the side label and the stack spacing leave.
            XCTAssertEqual(m.grid.width + 8 + side.width, Double(windowWidth), accuracy: 1.5,
                           "the grid doesn't take the rest of the row")
            XCTAssertEqual(side.x, m.grid.x + m.grid.width + 8, accuracy: 1.5, "the side label isn't after the grid")
            assertEqualSplit(m, natural: natural)
            assertCentered(m, natural: natural)
        }
    }

    func testWidenedGridFollowsResize() throws {
        let natural = try measure(b2(), name: "B2")
        try withWindow(b1()) { root in
            let window = try XCTUnwrap(currentWindow)
            for width in [360, 640] {
                gtk_window_set_default_size(windowPointer(window), gint(width), 300)
                spin()
                let m = try Measure(root, name: "B1@\(width)")
                XCTAssertEqual(m.grid.width, Double(width), accuracy: 1, "the grid doesn't follow the window to \(width)")
                assertEqualSplit(m, natural: natural)
                assertCentered(m, natural: natural)
            }
        }
    }

    // MARK: Assertions

    /// The natural column widths: in a grid that doesn't widen, each
    /// column is as wide as its widest cell.
    private func naturalColumns(_ natural: Measure) -> [Double] {
        [max(natural.labels["a"]!.width, natural.labels["b"]!.width),
         max(natural.labels["longer label"]!.width, natural.labels["c"]!.width)]
    }

    /// The columns of a grid widened to `m.grid.width` with the extra split
    /// equally and spacing 8, as SwiftUI does: (x, width) for each.
    private func expectedColumns(_ m: Measure, natural: Measure) -> [(x: Double, width: Double)] {
        let n = naturalColumns(natural)
        let extra = m.grid.width - (n[0] + 8 + n[1])
        let w0 = n[0] + extra / 2, w1 = n[1] + extra / 2
        return [(0, w0), (w0 + 8, w1)]
    }

    /// Each column grew by the same amount, with spacing unchanged: each
    /// cell's center is its expected column's center.
    private func assertEqualSplit(_ m: Measure, natural: Measure, line: UInt = #line) {
        let columns = expectedColumns(m, natural: natural)
        XCTAssertGreaterThan(columns[0].width, naturalColumns(natural)[0] + 1, "\(m.name): the grid didn't widen", line: line)
        for (text, column) in [("a", 0), ("longer label", 1), ("b", 0), ("c", 1)] {
            guard let cell = m.labels[text] else { XCTFail("\(m.name): no \(text)", line: line); continue }
            let col = columns[column]
            XCTAssertEqual(cell.x + cell.width / 2, col.x + col.width / 2, accuracy: 1,
                           "\(m.name): \(text) isn't at the center of column \(column) (equal split)", line: line)
        }
        print("GRID266 \(m.name): expected col0=[\(fmt(columns[0].x)), \(fmt(columns[0].width))]"
              + " col1=[\(fmt(columns[1].x)), \(fmt(columns[1].width))]")
    }

    /// Each text cell keeps its own width: not stretched to its column.
    private func assertCentered(_ m: Measure, natural: Measure, line: UInt = #line) {
        for text in ["a", "longer label", "b", "c"] {
            guard let cell = m.labels[text], let own = m.ownWidths[text] else {
                XCTFail("\(m.name): no \(text)", line: line); continue
            }
            XCTAssertEqual(cell.width, own, accuracy: 1, "\(m.name): \(text) is stretched", line: line)
        }
    }

    // MARK: Measuring

    private func measure<V: View>(_ view: V, name: String) throws -> Measure {
        var result: Measure?
        try withWindow(view) { root in result = try Measure(root, name: name) }
        return try XCTUnwrap(result)
    }

    /// A grid's frame (in the root's coordinates), its two columns and
    /// cells (in the grid's), and its full-width row if it has one.
    private struct Measure {
        let name: String
        var grid: Bounds
        var labels: [String: Bounds] = [:]
        /// Each label's own (natural) width.
        var ownWidths: [String: Double] = [:]
        var fullWidthRow: Bounds?

        init(_ root: Widget, name: String) throws {
            self.name = name
            let a = try label("a", in: root)
            let gridWidget = try gridOf(a)
            grid = bounds(gridWidget, in: root)
            for text in ["a", "longer label", "b", "c"] {
                let w = try label(text, in: root)
                labels[text] = bounds(w, in: gridWidget)
                var minimum: gint = 0, natural: gint = 0
                gtk_widget_measure(w, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, &natural, nil, nil)
                ownWidths[text] = Double(natural)
            }
            // The full-width row: the grid child that spans both columns.
            var child = gtk_widget_get_first_child(gridWidget)
            while let c = child {
                let b = bounds(c, in: gridWidget)
                if !containsLabel(c), b.height < 20 { fullWidthRow = b }
                child = gtk_widget_get_next_sibling(c)
            }
            print("GRID266 \(name): grid x=\(fmt(grid.x)) w=\(fmt(grid.width)) type=\(typeName(gridWidget))"
                  + " a.x=\(fmt(labels["a"]!.x)) a.w=\(fmt(labels["a"]!.width))"
                  + " longer.x=\(fmt(labels["longer label"]!.x)) longer.w=\(fmt(labels["longer label"]!.width))"
                  + " b.x=\(fmt(labels["b"]!.x)) c.x=\(fmt(labels["c"]!.x))"
                  + (fullWidthRow.map { " row=[\(fmt($0.x)), \(fmt($0.width))]" } ?? ""))
        }
    }
}

// MARK: - Widget helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct Bounds {
    let x, y, width, height: Double
}

private func fmt(_ v: Double) -> String { String(format: "%.1f", v) }

private struct GridTestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func bounds(_ w: Widget, in target: Widget) -> Bounds {
    var rect = graphene_rect_t()
    _ = gtk_widget_compute_bounds(w, target, &rect)
    return Bounds(x: Double(rect.origin.x), y: Double(rect.origin.y),
                  width: Double(rect.size.width), height: Double(rect.size.height))
}

private func label(_ text: String, in root: Widget) throws -> Widget {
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
    guard let w = find(root) else { throw GridTestError("no label \"\(text)\"") }
    return w
}

private func containsLabel(_ w: Widget) -> Bool {
    if gtk_swift_is_label(w) != 0 { return true }
    var child = gtk_widget_get_first_child(w)
    while let c = child {
        if containsLabel(c) { return true }
        child = gtk_widget_get_next_sibling(c)
    }
    return false
}

/// The Grid widget: the nearest GtkGrid or GtkFixed above the label.
private func gridOf(_ label: Widget) throws -> Widget {
    var w = gtk_widget_get_parent(label)
    while let p = w {
        let name = typeName(p)
        if name == "GtkGrid" || name == "GtkFixed" { return p }
        w = gtk_widget_get_parent(p)
    }
    throw GridTestError("no grid above the label")
}

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

/// The window `withWindow` is showing.
private var currentWindow: Widget?

private func withWindow<V: View>(_ view: V, width: Int = 500, _ body: (Widget) throws -> Void) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), gint(width), 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    currentWindow = window
    defer {
        currentWindow = nil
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
