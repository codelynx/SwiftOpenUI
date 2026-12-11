#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.shadow(radius:)`: SwiftUI's radius is about the blur's σ, and a CSS blur
/// length is 2σ, so GTK4 draws a `2 × radius` blur and leaves that much room
/// on each side, shifted by the offset.
final class GTK4ShadowTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    func testBlurIsTwiceTheRadius() {
        let css = gtkShadowCSS(color: .black, radius: 4, x: 0, y: 0)
        XCTAssertTrue(css.contains("box-shadow: 0px 0px 8px rgba(0,0,0,1.00);"), css)
        XCTAssertTrue(css.contains("margin: 8px 8px 8px 8px;"), css)
    }

    /// Margins are top, right, bottom, left: the blur on each side, plus the
    /// offset on the side the shadow moves toward.
    func testMarginsFollowTheOffset() {
        let css = gtkShadowCSS(color: .black, radius: 3, x: 4, y: 4)
        XCTAssertTrue(css.contains("box-shadow: 4px 4px 6px"), css)
        XCTAssertTrue(css.contains("margin: 2px 10px 10px 2px;"), css)
        // An offset wider than the blur leaves no room on the far side.
        let far = gtkShadowCSS(color: .black, radius: 1, x: -5, y: 0)
        XCTAssertTrue(far.contains("margin: 2px 0px 2px 7px;"), far)
    }

    func testZeroRadiusHasNoBlurOrRoom() {
        let css = gtkShadowCSS(color: .black, radius: 0, x: 0, y: 0)
        XCTAssertTrue(css.contains("box-shadow: 0px 0px 0px"), css)
        XCTAssertTrue(css.contains("margin: 0px 0px 0px 0px;"), css)
    }

    /// The rendered widget takes the room: it grows by the margins, and its
    /// content moves by the top and left ones.
    func testRenderedShadowLeavesRoomForTheBlur() throws {
        let plain = try render(VStack { Text("x") })
        defer { g_object_unref(gpointer(plain)) }
        let shadowed = try render(VStack { Text("x").shadow(color: .black, radius: 4, x: 2, y: -3) })
        defer { g_object_unref(gpointer(shadowed)) }
        let p = layout(plain), s = layout(shadowed)
        // blur 8: left 6, right 10, top 11, bottom 5.
        XCTAssertEqual(s.size[0] - p.size[0], 16)
        XCTAssertEqual(s.size[1] - p.size[1], 16)
        XCTAssertEqual(s.label[0] - p.label[0], 6)
        XCTAssertEqual(s.label[1] - p.label[1], 11)
    }
}

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

/// Allocates `root` at its natural size; that size and the label's origin.
private func layout(_ root: Widget) -> (size: [Int], label: [Int]) {
    var width: gint = 0, height: gint = 0
    gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
    gtk_widget_measure(root, GTK_ORIENTATION_VERTICAL, width, nil, &height, nil, nil)
    gtk_widget_allocate(root, width, height, -1, nil)
    var label: Widget?
    func walk(_ widget: Widget) {
        if gtk_swift_is_label(widget) != 0 { label = widget }
        var child = gtk_widget_get_first_child(widget)
        while let c = child { walk(c); child = gtk_widget_get_next_sibling(c) }
    }
    walk(root)
    var origin = graphene_point_t()
    var zero = graphene_point_t()
    if let label {
        _ = gtk_widget_compute_point(label, root, &zero, &origin)
    }
    return ([Int(width), Int(height)], [Int(origin.x), Int(origin.y)])
}
#endif
