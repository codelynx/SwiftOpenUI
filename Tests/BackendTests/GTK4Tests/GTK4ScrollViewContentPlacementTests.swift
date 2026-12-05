import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge
import Foundation

/// Issue #107: content shorter than its ScrollView must sit at the start of
/// the scroll axis, as in SwiftUI. GtkViewport stretches a `valign = FILL`
/// child to the whole viewport, and a stretched GtkLabel then centers its
/// text (yalign 0.5), so a lone `Text` in a tall vertical ScrollView was
/// drawn vertically centered. The parity comparison can't see this (a
/// stretched text leaf counts as a text-metric difference), so these tests
/// check the label's allocation directly.
final class GTK4ScrollViewContentPlacementTests: XCTestCase {
    typealias Widget = UnsafeMutablePointer<GtkWidget>

    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: - Helpers

    private func windowPointer(_ widget: Widget) -> UnsafeMutablePointer<GtkWindow> {
        UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkWindow.self)
    }

    /// Present `view` in a real window and run `body` once it is allocated.
    private func withPresented<V: View>(_ view: V, _ body: (Widget) throws -> Void) throws {
        let content = widgetFromOpaque(gtkRenderView(view))
        let window = gtk_window_new()!
        defer { gtk_window_destroy(windowPointer(window)) }
        gtk_window_set_default_size(windowPointer(window), 300, 300)
        gtk_window_set_child(windowPointer(window), content)
        gtk_window_present(windowPointer(window))
        var iterations = 0
        while gtk_widget_get_width(content) == 0, iterations < 1000 {
            _ = g_main_context_iteration(nil, 0)
            iterations += 1
        }
        guard gtk_widget_get_width(content) > 0 else {
            throw XCTSkip("window never allocated (no compositor?)")
        }
        for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
        try body(content)
    }

    private func typeName(_ w: Widget) -> String {
        String(cString: g_type_name(gtk_swift_get_widget_type(w)))
    }

    private func descendants(of root: Widget, typeName name: String) -> [Widget] {
        var found: [Widget] = []
        func visit(_ w: Widget) {
            if typeName(w) == name { found.append(w) }
            var c = gtk_widget_get_first_child(w)
            while let child = c {
                visit(child)
                c = gtk_widget_get_next_sibling(child)
            }
        }
        visit(root)
        return found
    }

    /// Bounds of `widget` relative to its enclosing GtkViewport.
    private func boundsInViewport(_ widget: Widget) throws -> graphene_rect_t {
        let viewport = try XCTUnwrap(gtk_widget_get_ancestor(widget, gtk_viewport_get_type()))
        var bounds = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(widget, viewport, &bounds), 0)
        return bounds
    }

    private func viewportSize(of root: Widget) throws -> (width: Int32, height: Int32) {
        let viewport = try XCTUnwrap(descendants(of: root, typeName: "GtkViewport").first)
        return (gtk_widget_get_width(viewport), gtk_widget_get_height(viewport))
    }

    // MARK: - Tests

    func testLoneTextInTallVerticalScrollViewSitsAtTop() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        try withPresented(ScrollView { Text("Row") }.frame(width: 120, height: 120)) { root in
            let label = try XCTUnwrap(descendants(of: root, typeName: "GtkLabel").first)
            let viewport = try viewportSize(of: root)
            let bounds = try boundsInViewport(label)
            XCTAssertEqual(viewport.height, 120, "fixture: viewport should be the frame's height")
            XCTAssertEqual(bounds.origin.y, 0, "label must start at the top of the viewport")
            XCTAssertLessThan(
                gtk_widget_get_height(label), viewport.height / 2,
                "label must keep its natural height, not be stretched (and its text centered) over the viewport"
            )
        }
    }

    func testLoneTextInWideHorizontalScrollViewSitsAtLeading() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        try withPresented(ScrollView(.horizontal) { Text("Row") }.frame(width: 200, height: 60)) { root in
            let label = try XCTUnwrap(descendants(of: root, typeName: "GtkLabel").first)
            let viewport = try viewportSize(of: root)
            let bounds = try boundsInViewport(label)
            XCTAssertEqual(viewport.width, 200, "fixture: viewport should be the frame's width")
            XCTAssertEqual(bounds.origin.x, 0, "label must start at the leading edge of the viewport")
            XCTAssertLessThan(
                gtk_widget_get_width(label), viewport.width / 2,
                "label must keep its natural width, not be stretched (and its text centered) over the viewport"
            )
        }
    }

    func testVStackInTallVerticalScrollViewStillLaysOutFromTop() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let view = ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("One")
                Text("Two")
            }
        }
        .frame(width: 120, height: 120)
        try withPresented(view) { root in
            let labels = descendants(of: root, typeName: "GtkLabel")
            XCTAssertEqual(labels.count, 2)
            let first = try boundsInViewport(labels[0])
            let second = try boundsInViewport(labels[1])
            XCTAssertEqual(first.origin.y, 0, "first row must be at the top")
            XCTAssertEqual(
                second.origin.y, first.origin.y + first.size.height + 4, accuracy: 0.5,
                "second row must follow the first with the stack's spacing"
            )
        }
    }

    func testExpandingContentStillFillsTheCrossAxis() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        // The fix must touch only the scroll axis: content that fills
        // horizontally in a vertical ScrollView still spans the viewport.
        let view = ScrollView { Text("Row").frame(maxWidth: .infinity) }
            .frame(width: 120, height: 120)
        try withPresented(view) { root in
            let viewport = try viewportSize(of: root)
            let child = try XCTUnwrap(gtk_viewport_get_child(OpaquePointer(
                try XCTUnwrap(descendants(of: root, typeName: "GtkViewport").first)
            )))
            XCTAssertEqual(gtk_widget_get_width(child), viewport.width)
        }
    }
}
