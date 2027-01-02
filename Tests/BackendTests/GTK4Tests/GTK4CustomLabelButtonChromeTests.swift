import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4CustomLabelButtonChromeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    func testDefaultStyleKeepsPaddingAroundAViewLabel() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        let label = naturalWidth(Text("Restart").frame(width: 100))
        let bordered = naturalWidth(Button(action: {}) { Text("Restart").frame(width: 100) })
        let plain = naturalWidth(Button(action: {}) { Text("Restart").frame(width: 100) }.buttonStyle(.plain))

        XCTAssertGreaterThan(bordered, label)
        XCTAssertEqual(plain, label)
    }

    private func naturalWidth(_ view: some View) -> Int32 {
        let widget = widgetFromOpaque(gtkRenderView(view))
        g_object_ref_sink(gpointer(widget))
        defer { g_object_unref(gpointer(widget)) }
        var natural: gint = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
        return natural
    }
}
