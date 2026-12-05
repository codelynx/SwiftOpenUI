#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A padding value changed in place replaces the old one: `PaddedView` renders
/// it as margins on its content, and the update sets those margins.
final class GTK4PaddingUpdateTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    func testPaddingChangeReplacesTheOldValue() throws {
        for (from, to) in [(1, 8), (8, 1)] {
            binding = nil
            let root = try render(Padded(initial: from))
            defer { g_object_unref(gpointer(root)) }
            binding?.wrappedValue = to
            for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
            let fresh = try render(Padded(initial: to))
            defer { g_object_unref(gpointer(fresh)) }
            XCTAssertEqual(labelOrigin(in: root), labelOrigin(in: fresh), "\(from) → \(to)")
            XCTAssertEqual(labelOrigin(in: fresh), [to, to])
        }
    }
}

private nonisolated(unsafe) var binding: Binding<Int>?

private struct Padded: View {
    @SwiftOpenUI.State var n: Int
    init(initial: Int) { _n = SwiftOpenUI.State(wrappedValue: initial) }
    var body: some View {
        if binding == nil { binding = $n }
        return VStack { Text("x").padding(n) }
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

/// Allocates `root` at its natural size; the label's origin in it.
private func labelOrigin(in root: Widget) -> [Int] {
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
    var bounds = graphene_rect_t()
    guard let label, gtk_widget_compute_bounds(label, root, &bounds) != 0 else { return [] }
    return [Int(bounds.origin.x.rounded()), Int(bounds.origin.y.rounded())]
}
#endif
