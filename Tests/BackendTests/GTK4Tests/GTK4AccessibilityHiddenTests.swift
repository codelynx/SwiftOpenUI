import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4AccessibilityHiddenTests: XCTestCase {
    func testHiddenViewIsMarkedForScreenReaders() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize.")

        let shown = widgetFromOpaque(gtkRenderView(Text("shown").accessibilityHidden(false)))
        let hidden = widgetFromOpaque(gtkRenderView(Text("hidden").accessibilityHidden(true)))
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(boxPointer(box), shown)
        gtk_box_append(boxPointer(box), hidden)
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), box)
        defer { gtk_window_destroy(windowPointer(window)) }
        gtk_window_present(windowPointer(window))
        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline { g_main_context_iteration(nil, 0) }

        XCTAssertEqual(gtk_swift_accessible_is_hidden(shown), 0)
        XCTAssertNotEqual(gtk_swift_accessible_is_hidden(hidden), 0)
    }
}
