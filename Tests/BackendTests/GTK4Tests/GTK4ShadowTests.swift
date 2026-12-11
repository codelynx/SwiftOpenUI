#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.shadow(radius:)`: SwiftUI's radius is about the blur's σ, and a CSS blur
/// length is 2σ, so GTK4 draws a `2 × radius` blur. As in SwiftUI, the
/// shadow takes no layout space (#395).
final class GTK4ShadowTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    func testBlurIsTwiceTheRadius() {
        let css = gtkShadowCSS(color: .black, radius: 4, x: 0, y: 0)
        XCTAssertEqual(css, "box-shadow: 0px 0px 8px rgba(0,0,0,1.00);")
        XCTAssertEqual(gtkShadowCSS(color: .black, radius: 3, x: 4, y: -2),
                       "box-shadow: 4px -2px 6px rgba(0,0,0,1.00);")
    }

    func testZeroRadiusHasNoBlur() {
        XCTAssertEqual(gtkShadowCSS(color: .black, radius: 0, x: 0, y: 0),
                       "box-shadow: 0px 0px 0px rgba(0,0,0,1.00);")
    }

    /// No margin: the shadow can't push neighbors or override a margin
    /// another modifier set on the same widget.
    func testCSSSetsNoMargin() {
        XCTAssertFalse(gtkShadowCSS(color: .black, radius: 4, x: 2, y: -3).contains("margin"))
    }

    /// The view keeps its size and its content's origin, and a neighbor
    /// stays where it is without the shadow.
    func testShadowTakesNoLayoutSpace() throws {
        let plain = try render(HStack(spacing: 4) { Text("x"); Text("next") })
        defer { g_object_unref(gpointer(plain)) }
        let shadowed = try render(HStack(spacing: 4) {
            Text("x").shadow(color: .black, radius: 4, x: 2, y: -3)
            Text("next")
        })
        defer { g_object_unref(gpointer(shadowed)) }
        let p = layout(plain), s = layout(shadowed)
        XCTAssertEqual(s.size, p.size)
        XCTAssertEqual(s.labels, p.labels)
        XCTAssertEqual(s.labels.count, 2)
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

/// Allocates `root` at its natural size; that size and each label's origin.
private func layout(_ root: Widget) -> (size: [Int], labels: [[Int]]) {
    var width: gint = 0, height: gint = 0
    gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
    gtk_widget_measure(root, GTK_ORIENTATION_VERTICAL, width, nil, &height, nil, nil)
    gtk_widget_allocate(root, width, height, -1, nil)
    var labels: [Widget] = []
    func walk(_ widget: Widget) {
        if gtk_swift_is_label(widget) != 0 { labels.append(widget) }
        var child = gtk_widget_get_first_child(widget)
        while let c = child { walk(c); child = gtk_widget_get_next_sibling(c) }
    }
    walk(root)
    let origins = labels.map { label -> [Int] in
        var origin = graphene_point_t()
        var zero = graphene_point_t()
        _ = gtk_widget_compute_point(label, root, &zero, &origin)
        return [Int(origin.x), Int(origin.y)]
    }
    return ([Int(width), Int(height)], origins)
}
#endif
