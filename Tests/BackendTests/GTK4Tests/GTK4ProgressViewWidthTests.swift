import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4ProgressViewWidthTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    func testBarsSideBySideFitANarrowWidth() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        let widget = widgetFromOpaque(gtkRenderView(HStack {
            ProgressView(value: 0.8)
            ProgressView(value: 0.4)
            ProgressView(value: 0.2)
        }))
        let window = gtk_window_new()!
        defer { gtk_window_destroy(windowPointer(window)) }
        gtk_window_set_child(windowPointer(window), widget)
        var minimum: gint = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, nil, nil, nil)

        XCTAssertLessThanOrEqual(minimum, 60)
    }
}
