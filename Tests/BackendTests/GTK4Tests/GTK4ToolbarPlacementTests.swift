import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// SwiftUI's semantic toolbar placements and `ToolbarItemGroup` in a
/// NavigationStack's GtkHeaderBar: navigation and cancellation are packed
/// at the start, the others at the end, and a group's buttons stay together
/// in order. Real mapped window.
final class GTK4ToolbarPlacementTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testSemanticPlacementsPackAtTheirEdge() throws {
        let view = NavigationStack {
            Text("content").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") {} }
                ToolbarItem(placement: .navigation) { Button("Sidebar") {} }
                ToolbarItem(placement: .confirmationAction) { Button("Done") {} }
                ToolbarItem(placement: .destructiveAction) { Button("Delete") {} }
                ToolbarItem(placement: .automatic) { Button("More") {} }
            }
        }
        let window = try presented(view)
        defer { close(window) }

        let header = try XCTUnwrap(headerBar(in: window), "no header bar")
        XCTAssertEqual(Set(buttonTitles(in: header, side: .start)), ["Cancel", "Sidebar"])
        XCTAssertEqual(Set(buttonTitles(in: header, side: .end)), ["Done", "Delete", "More"])
    }

    func testGroupButtonsStayTogetherInOrder() throws {
        let view = NavigationStack {
            Text("content").toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Add") {}
                    Button("Train") {}
                    Button("Share") {}
                }
            }
        }
        let window = try presented(view)
        defer { close(window) }

        let header = try XCTUnwrap(headerBar(in: window), "no header bar")
        XCTAssertEqual(buttonTitles(in: header, side: .end), ["Add", "Train", "Share"])
        XCTAssertEqual(buttonTitles(in: header, side: .start), [])
    }

    /// Outside a `.toolbar` (which doesn't compile in SwiftUI) a group shows
    /// its views in a row, instead of crashing in its `body`.
    func testGroupOutsideAToolbarShowsItsViewsInARow() throws {
        let view = VStack {
            ToolbarItemGroup {
                Button("Add") {}
                Button("Share") {}
            }
        }
        let window = try presented(view)
        defer { close(window) }

        var buttons: [Widget] = []
        walk(window) { w in if typeName(w) == "GtkButton" { buttons.append(w) } }
        let titles = buttons.compactMap { w in
            gtk_button_get_label(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkButton.self)).map { String(cString: $0) }
        }
        XCTAssertEqual(titles, ["Add", "Share"])
        guard buttons.count == 2 else { return }
        var a = graphene_rect_t(), b = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(buttons[0], window, &a), 0)
        XCTAssertNotEqual(gtk_widget_compute_bounds(buttons[1], window, &b), 0)
        XCTAssertLessThan(a.origin.x, b.origin.x, "side by side")
        XCTAssertEqual(a.origin.y, b.origin.y, accuracy: 1, "in one row")
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private enum Side { case start, end }

private func presented<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 600, 300)
    gtk_window_set_child(windowPointer(window), content)
    // As a Window scene does: the NavigationStack's header bar becomes the
    // window's titlebar.
    if let titlebar = findTitlebar(in: content) {
        gtk_window_set_titlebar(windowPointer(window), titlebar)
    }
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
    return window
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    spin()
}

private func spin() {
    let end = Date().addingTimeInterval(0.3)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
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

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

private func headerBar(in window: Widget) -> Widget? {
    var found: Widget?
    walk(window) { w in if found == nil, typeName(w) == "GtkHeaderBar" { found = w } }
    return found
}

/// The titles of the shown buttons packed at `side` of `header`, in order
/// (not the stack's own back button, hidden at its root).
private func buttonTitles(in header: Widget, side: Side) -> [String] {
    var centerBox: Widget?
    walk(header) { w in if centerBox == nil, typeName(w) == "GtkCenterBox" { centerBox = w } }
    guard let box = centerBox else { return [] }
    let centerBoxPointer = OpaquePointer(box)
    let sideWidget = side == .start
        ? gtk_center_box_get_start_widget(centerBoxPointer)
        : gtk_center_box_get_end_widget(centerBoxPointer)
    guard let packed = sideWidget else { return [] }
    var titles: [String] = []
    walk(packed) { w in
        if typeName(w) == "GtkButton", gtk_widget_get_mapped(w) != 0,
           let label = gtk_button_get_label(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkButton.self)) {
            titles.append(String(cString: label))
        }
    }
    return titles
}
