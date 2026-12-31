import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4ProgressViewTintTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testTintColorsTheFilledPartOfTheBar() throws {
        let colors = try barColors(ProgressView(value: 1).tint(Color(red: 1, green: 0, blue: 0)))
        XCTAssertTrue(colors.contains([255, 0, 0]), "\(colors)")
    }

    func testAnUntintedSiblingKeepsItsColor() throws {
        let colors = try barColors(
            VStack {
                ProgressView(value: 1).tint(Color(red: 1, green: 0, blue: 0))
                ProgressView(value: 1).tint(Color(red: 0, green: 1, blue: 0))
                ProgressView(value: 1)
            })
        XCTAssertEqual(colors.count, 3, "\(colors)")
        XCTAssertTrue(colors.contains([255, 0, 0]), "\(colors)")
        XCTAssertTrue(colors.contains([0, 255, 0]), "\(colors)")
    }
}

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func barColors<V: View>(_ view: V) throws -> [[UInt8]] {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 200, 100)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    defer { gtk_window_destroy(windowPointer(window)) }
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
    return bars(in: content).compactMap(middleColor)
}

private func bars(in widget: Widget) -> [Widget] {
    if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkProgressBar" {
        return [widget]
    }
    var result: [Widget] = []
    var child = gtk_widget_get_first_child(widget)
    while let current = child {
        result += bars(in: current)
        child = gtk_widget_get_next_sibling(current)
    }
    return result
}

private func middleColor(_ widget: Widget) -> [UInt8]? {
    let width = Int(gtk_widget_get_width(widget)), height = Int(gtk_widget_get_height(widget))
    guard width > 0, height > 0,
          let native = gtk_widget_get_native(widget),
          let renderer = gtk_native_get_renderer(native),
          let paintable = gtk_widget_paintable_new(widget),
          let snapshot = gtk_snapshot_new() else { return nil }
    defer { g_object_unref(gpointer(paintable)) }
    gdk_paintable_snapshot(paintable, snapshot, Double(width), Double(height))
    guard let node = gtk_snapshot_free_to_node(snapshot) else { return nil }
    defer { gsk_render_node_unref(node) }
    var bounds = graphene_rect_t()
    graphene_rect_init(&bounds, 0, 0, Float(width), Float(height))
    guard let texture = gsk_renderer_render_texture(renderer, node, &bounds) else { return nil }
    defer { g_object_unref(gpointer(texture)) }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
    let column = stride(from: width / 2 * 4, to: bytes.count, by: width * 4)
    let opaque = column.filter { bytes[$0 + 3] == 255 }
    guard !opaque.isEmpty else { return nil }
    let index = opaque[opaque.count / 2]
    return [bytes[index + 2], bytes[index + 1], bytes[index]]
}
