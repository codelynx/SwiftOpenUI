import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #355 made `.imageScale(_:)` on a view set `\.imageScale` for the images
/// below; an image's own `.imageScale(_:)` wins. GTK4 picks it up through
/// EnvironmentModifierView: each symbol's size follows its scale, the
/// environment is restored after the container (Web leaked it to the next
/// sibling), and a container scale in @State resizes the symbols when it
/// changes.
final class GTK4ImageScaleEnvironmentTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testContainerScaleWithAnImageOverridingItAndASiblingAfter() throws {
        let root = try render(Stars(probe: ScaleProbe()))
        defer { g_object_unref(gpointer(root)) }
        XCTAssertEqual(symbolSizes(in: root),
                       [ImageScale.large.pointSize, ImageScale.small.pointSize,
                        ImageScale.medium.pointSize])
    }

    func testChangingTheContainerScaleResizesTheSymbols() throws {
        let probe = ScaleProbe()
        let root = try render(Stars(probe: probe))
        defer { g_object_unref(gpointer(root)) }
        for scale in [ImageScale.small, .medium, .large] {
            probe.scale?.wrappedValue = scale
            spin()
            XCTAssertEqual(symbolSizes(in: root),
                           [scale.pointSize, ImageScale.small.pointSize,
                            ImageScale.medium.pointSize], "container scale \(scale)")
        }
    }
}

// MARK: - Fixtures

private final class ScaleProbe {
    var scale: Binding<ImageScale>?
}

/// The handoff's shape, with the container's scale in @State.
private struct Stars: View {
    let probe: ScaleProbe
    @SwiftOpenUI.State var scale = ImageScale.large
    var body: some View {
        let _ = { probe.scale = $scale }()
        VStack {
            HStack {
                Image(systemName: "star")
                Image(systemName: "star").imageScale(.small)
            }
            .imageScale(scale)
            Image(systemName: "star")
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

/// The width of each symbol (an em square holding the glyph's label, its
/// em its scale's point size at body size), in tree order.
private func symbolSizes(in root: Widget) -> [Int] {
    var sizes: [Int] = []
    func walk(_ widget: Widget) {
        if gtk_swift_is_label(widget) != 0,
           String(cString: gtk_label_get_label(OpaquePointer(widget))).hasPrefix("<span font_family="),
           let box = gtk_widget_get_parent(widget) {
            var width: gint = 0
            gtk_widget_measure(box, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
            sizes.append(Int(width))
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            walk(c)
            child = gtk_widget_get_next_sibling(c)
        }
    }
    walk(root)
    return sizes
}
