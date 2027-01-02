import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4ToggleLabelsHiddenTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    func testHiddenLabelIsNotDrawn() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        for style in [ToggleStyleType.automatic, .checkbox, .switch] {
            let shown = widgetFromOpaque(gtkRenderView(
                Toggle("Game mode", isOn: .constant(true)).toggleStyle(style)))
            let hidden = widgetFromOpaque(gtkRenderView(
                Toggle("Game mode", isOn: .constant(true)).toggleStyle(style).labelsHidden()))

            XCTAssertEqual(labels(in: shown), ["Game mode"], "\(style)")
            XCTAssertEqual(labels(in: hidden), [], "\(style)")
            XCTAssertNotEqual(
                gtk_test_accessible_has_property(OpaquePointer(hidden), GTK_ACCESSIBLE_PROPERTY_LABEL),
                0, "\(style): a screen reader still gets the label")
        }
    }

    private func labels(in widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
        var result: [String] = []
        if String(cString: g_type_name_from_instance(
            UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self))) == "GtkLabel" {
            result.append(String(cString: gtk_label_get_text(OpaquePointer(widget))))
        }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            result += labels(in: current)
            child = gtk_widget_get_next_sibling(current)
        }
        return result
    }
}
