import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #261, rule 2: outside a Grid, a GridRow acts like a Group, as in SwiftUI.
/// Its cells join the enclosing stack: stacked in a VStack, in the row of an
/// HStack with the HStack's spacing. On its own it's a vertical box, as a
/// bare Group is. Each stack is checked on the plain GtkBox and on the
/// shared space layout (a Spacer). Positions are label border boxes in the
/// root's coordinates. Real mapped window.
final class GTK4GridRowOutsideGridTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: VStack

    func testVStackStacksGridRowCells() throws {
        try withWindow(VStack(spacing: 4) {
            Text("top")
            GridRow { Text("a"); Text("b") }
        }) { root in try assertStacked(root, spacing: 4) }
    }

    func testVStackStacksGridRowCellsOnSpaceLayout() throws {
        try withWindow(VStack(spacing: 4) {
            Text("top")
            GridRow { Text("a"); Text("b") }
            Spacer()
        }) { root in try assertStacked(root, spacing: 4) }
    }

    // MARK: HStack

    /// 12, not 4: the old GridRow box spaced its cells by 4 on Win32 and 0
    /// here, either of which could hide a missing stack spacing.
    func testHStackPutsGridRowCellsInRow() throws {
        try withWindow(HStack(spacing: 12) {
            Text("x")
            GridRow { Text("a"); Text("b") }
        }) { root in try assertInRow(root, spacing: 12) }
    }

    func testHStackPutsGridRowCellsInRowOnSpaceLayout() throws {
        try withWindow(HStack(spacing: 12) {
            Text("x")
            GridRow { Text("a"); Text("b") }
            Spacer()
        }) { root in try assertInRow(root, spacing: 12) }
    }

    // MARK: On its own

    func testGridRowOnItsOwnIsVertical() throws {
        try withWindow(GridRow { Text("a"); Text("b") }) { root in
            let a = try label("a", in: root), b = try label("b", in: root)
            XCTAssertGreaterThanOrEqual(b.y, a.y + a.height - 0.5, "b isn't below a")
            XCTAssertEqual(a.x, b.x, accuracy: 0.5, "a and b aren't in one column")
        }
    }

    // MARK: In a Grid: unchanged

    func testGridRowsInGridStayRows() throws {
        try withWindow(Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { Text("a"); Text("b") }
            GridRow { Text("c"); Text("d") }
        }) { root in
            let a = try label("a", in: root), b = try label("b", in: root)
            let c = try label("c", in: root), d = try label("d", in: root)
            XCTAssertEqual(a.y, b.y, accuracy: 0.5, "a row's cells aren't side by side")
            XCTAssertEqual(c.y, d.y, accuracy: 0.5)
            XCTAssertGreaterThan(c.y, a.y, "the second row isn't below the first")
            XCTAssertEqual(c.x, a.x, accuracy: 0.5, "column 0 doesn't line up")
            XCTAssertEqual(d.x, b.x, accuracy: 0.5, "column 1 doesn't line up")
            XCTAssertGreaterThan(b.x, a.x)
        }
    }

    // MARK: Rebuild and descriptor

    /// A parent rebuild keeps the cells in the stack and shows the new text.
    func testRebuildKeepsCellsInStack() throws {
        let probe = Probe()
        try withWindow(Rebuilding(probe: probe)) { root in
            try assertStacked(root, spacing: 4, suffix: " v0")
            probe.version.wrappedValue = 1
            spin()
            try assertStacked(root, spacing: 4, suffix: " v1")
        }
    }

    /// The descriptor matches the render: a loose GridRow describes as its
    /// cells, in a stack and in a Group.
    func testDescriptor() {
        let stack = gtkDescribeView(VStack {
            Text("top")
            GridRow { Text("a"); Text("b") }
        })
        XCTAssertEqual(stack.kind, .vStack)
        XCTAssertEqual(stack.children.map(\.kind), [.text, .text, .text])

        let hstack = gtkDescribeView(HStack {
            Text("x")
            GridRow { Text("a"); Text("b") }
        })
        XCTAssertEqual(hstack.children.map(\.kind), [.text, .text, .text])

        let group = gtkDescribeView(Group {
            Text("top")
            GridRow { Text("a"); Text("b") }
        })
        XCTAssertEqual(group.children.map(\.kind), [.text, .text, .text])
    }

    // MARK: Helpers

    /// top, a, b stacked, `spacing` apart, centered on one another.
    private func assertStacked(_ root: Widget, spacing: Double, suffix: String = "", line: UInt = #line) throws {
        let top = try label("top" + suffix, in: root)
        let a = try label("a" + suffix, in: root), b = try label("b" + suffix, in: root)
        XCTAssertEqual(a.y - (top.y + top.height), spacing, accuracy: 1, "a isn't right below top", line: line)
        XCTAssertEqual(b.y - (a.y + a.height), spacing, accuracy: 1, "b isn't right below a", line: line)
        // VStack centers its children by default.
        XCTAssertEqual(a.midX, top.midX, accuracy: 1, "a isn't aligned with top", line: line)
        XCTAssertEqual(b.midX, a.midX, accuracy: 1, "a and b aren't aligned", line: line)
    }

    /// x, a, b in one row, each `spacing` after the one before.
    private func assertInRow(_ root: Widget, spacing: Double, line: UInt = #line) throws {
        let x = try label("x", in: root), a = try label("a", in: root), b = try label("b", in: root)
        XCTAssertEqual(a.y, x.y, accuracy: 0.5, "a isn't in the row", line: line)
        XCTAssertEqual(b.y, x.y, accuracy: 0.5, "b isn't in the row", line: line)
        XCTAssertEqual(a.x - (x.x + x.width), spacing, accuracy: 1, "gap x to a", line: line)
        XCTAssertEqual(b.x - (a.x + a.width), spacing, accuracy: 1, "gap a to b isn't the stack's spacing", line: line)
    }
}

// MARK: - Fixtures

private final class Probe {
    var version: Binding<Int>!
}

private struct Rebuilding: View {
    let probe: Probe
    @SwiftOpenUI.State var version = 0
    var body: some View {
        probe.version = $version
        let version = version
        return VStack(spacing: 4) {
            Text("top v\(version)")
            GridRow { Text("a v\(version)"); Text("b v\(version)") }
        }
    }
}

// MARK: - Widget helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct Bounds {
    let x, y, width, height: Double
    var midX: Double { x + width / 2 }
}

private struct LabelNotFound: Error, CustomStringConvertible {
    let description: String
}

/// The border box, in `root`'s coordinates, of the label showing `text`.
private func label(_ text: String, in root: Widget) throws -> Bounds {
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
    guard let w = find(root) else { throw LabelNotFound(description: "no label \"\(text)\"") }
    var rect = graphene_rect_t()
    XCTAssertNotEqual(gtk_widget_compute_bounds(w, root, &rect), 0)
    return Bounds(x: Double(rect.origin.x), y: Double(rect.origin.y),
                  width: Double(rect.size.width), height: Double(rect.size.height))
}

private func withWindow<V: View>(_ view: V, _ body: (Widget) throws -> Void) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, 300)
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
