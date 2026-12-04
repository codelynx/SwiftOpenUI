import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// The window's root view is placed as SwiftUI places it: centered at its
/// natural size on an axis where it doesn't expand, filling the window on an
/// axis where it does (`gtkRootContentContainer`).
final class GTK4RootContentPlacementTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private typealias Frame = (x: Float, y: Float, width: Float, height: Float)

    /// Put `view` in a root container, allocate it as an 800 x 600 window,
    /// and read back the root view's frame.
    private func rootFrame<V: View>(_ view: V) throws -> Frame {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
        let content = widgetFromOpaque(gtkRenderView(view))
        let container = gtkRootContentContainer(content)
        g_object_ref_sink(gpointer(container))
        defer { g_object_unref(gpointer(container)) }
        var mw: gint = 0, mh: gint = 0
        gtk_widget_measure(container, GTK_ORIENTATION_HORIZONTAL, -1, &mw, nil, nil, nil)
        gtk_widget_measure(container, GTK_ORIENTATION_VERTICAL, 800, &mh, nil, nil, nil)
        gtk_widget_allocate(container, 800, 600, -1, nil)
        var b = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(content, container, &b), 0)
        return (b.origin.x, b.origin.y, b.size.width, b.size.height)
    }

    func testTextIsCenteredAtItsNaturalSize() throws {
        let f = try rootFrame(Text("Hello, SwiftOpenUI!").padding())
        XCTAssertLessThan(f.width, 400)
        XCTAssertLessThan(f.height, 100)
        XCTAssertEqual(f.x, (800 - f.width) / 2, accuracy: 1)
        XCTAssertEqual(f.y, (600 - f.height) / 2, accuracy: 1)
    }

    func testColorFillsTheWindow() throws {
        let f = try rootFrame(Color.blue)
        XCTAssertEqual(f.x, 0); XCTAssertEqual(f.y, 0)
        XCTAssertEqual(f.width, 800); XCTAssertEqual(f.height, 600)
    }

    /// A VStack ending in a Spacer fills the height and is centered across.
    func testFillsOnlyTheAxisThatExpands() throws {
        let f = try rootFrame(VStack(alignment: .leading) { Text("Title"); Spacer() })
        XCTAssertEqual(f.y, 0); XCTAssertEqual(f.height, 600)
        XCTAssertLessThan(f.width, 400)
        XCTAssertEqual(f.x, (800 - f.width) / 2, accuracy: 1)
    }

    func testInfiniteWidthFrameFillsAcross() throws {
        let f = try rootFrame(Text("Wide").frame(maxWidth: .infinity))
        XCTAssertEqual(f.x, 0); XCTAssertEqual(f.width, 800)
        XCTAssertEqual(f.y, (600 - f.height) / 2, accuracy: 1)
    }
}
