import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #194: a GridRow with a single cell rendered nothing on GTK4 (the core
/// GridRow.children bug fixed in #209). Its cell renders in column 0.
final class GTK4GridRowSingleCellTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testSingleCellRowRendersInColumnZero() throws {
        let (window, root) = try presented(
            Grid(horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Text("left")
                    Text("right")
                }
                GridRow {
                    Text("only")
                }
            }
        )
        defer { close(window) }
        let only = try XCTUnwrap(label("only", in: root), "the single cell isn't rendered")
        let left = try XCTUnwrap(label("left", in: root))
        let right = try XCTUnwrap(label("right", in: root))
        let onlyBounds = bounds(of: only, in: root)
        let leftBounds = bounds(of: left, in: root)
        let rightBounds = bounds(of: right, in: root)
        XCTAssertGreaterThan(onlyBounds.size.width, 0)
        // Column 0: below "left", and ending before column 1 starts.
        XCTAssertGreaterThan(onlyBounds.origin.y, leftBounds.origin.y)
        XCTAssertLessThan(onlyBounds.origin.x + onlyBounds.size.width, rightBounds.origin.x,
                          "only=\(onlyBounds) right=\(rightBounds)")
    }

    /// A single cell with a modifier is that whole view, modifier included.
    func testSingleModifiedCellKeepsItsModifier() throws {
        let (window, root) = try presented(
            Grid(horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Text("a")
                    Text("b")
                }
                GridRow {
                    Text("padded").padding(20)
                }
            }
        )
        defer { close(window) }
        let padded = try XCTUnwrap(label("padded", in: root), "the single cell isn't rendered")
        let a = try XCTUnwrap(label("a", in: root))
        // The padding pushes the text 20 points in from the column's edge.
        XCTAssertGreaterThanOrEqual(bounds(of: padded, in: root).origin.x - bounds(of: a, in: root).origin.x, 19)
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func presented<V: View>(_ view: V) throws -> (Widget, Widget) {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        gtk_window_destroy(windowPointer(window))
        throw XCTSkip("window never allocated (no compositor?)")
    }
    spin()
    return (window, content)
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    spin()
}

private func spin() {
    let end = Date().addingTimeInterval(0.1)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        usleep(2_000)
    }
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

/// The mapped label showing `text`.
private func label(_ text: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in
        guard found == nil, gtk_swift_is_label(w) != 0, gtk_widget_get_mapped(w) != 0,
              let t = gtk_label_get_text(OpaquePointer(w)), String(cString: t) == text else { return }
        found = w
    }
    return found
}

private func bounds(of widget: Widget, in root: Widget) -> graphene_rect_t {
    var rect = graphene_rect_t()
    _ = gtk_widget_compute_bounds(widget, root, &rect)
    return rect
}
