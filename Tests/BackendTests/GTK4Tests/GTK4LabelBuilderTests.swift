import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4LabelBuilderTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    func testBuildersDrawIconThenTitle() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        let widget = widgetFromOpaque(gtkRenderView(Label {
            Text("title")
        } icon: {
            Text("icon")
        }))

        XCTAssertEqual(labels(in: widget), ["icon", "title"])
    }

    func testSymbolNameIsDrawnAsAGlyph() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        let widget = widgetFromOpaque(gtkRenderView(Label("Settings", systemImage: "gear")))

        XCTAssertEqual(labels(in: widget).count, 2)
        XCTAssertEqual(labels(in: widget).last, "Settings")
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
