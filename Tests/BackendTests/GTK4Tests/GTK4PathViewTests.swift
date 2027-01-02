import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4PathViewTests: XCTestCase {
    func testPathAndTrimmedShapeRenderAsDrawingAreas() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize.")

        let views: [any View] = [
            Path { $0.addRect(CGRect(x: 0, y: 0, width: 4, height: 4)) },
            Circle().trim(from: 0, to: 0.5),
        ]
        for view in views {
            let widget = widgetFromOpaque(gtkRenderView(view))
            let name = String(cString: g_type_name_from_instance(
                UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self)))
            XCTAssertEqual(name, "GtkDrawingArea", "\(type(of: view))")
        }
    }
}
