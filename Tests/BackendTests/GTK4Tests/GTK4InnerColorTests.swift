import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// With two `.foregroundColor`s on one view the inner one wins, as in SwiftUI
/// (#634). Real mapped windows.
final class GTK4InnerColorTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []
    private static let red = Color(red: 1, green: 0, blue: 0), blue = Color(red: 0, green: 0, blue: 1)
    private static let green = Color(red: 0, green: 1, blue: 0)

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    private static let views: [(name: String, type: String, view: AnyView)] = [
        ("Text", "GtkLabel", AnyView(Text("text"))),
        ("Image", "GtkLabel", AnyView(Image(systemName: "star"))),
        ("Label", "GtkLabel", AnyView(Label("text", systemImage: "edit-find-symbolic"))),
        ("Label's icon", "GtkImage", AnyView(Label("text", systemImage: "edit-find-symbolic"))),
        ("HStack", "GtkLabel", AnyView(HStack { Text("text"); Text("more") })),
        ("VStack", "GtkLabel", AnyView(VStack { Text("text"); Text("more") })),
        ("shape", "GtkDrawingArea", AnyView(Rectangle().frame(width: 20, height: 20))),
        ("stateful view", "GtkLabel", AnyView(Changing(isOuter: false) { _ in Text("text") })),
    ]

    /// Red, green and blue of the first widget of `type`.
    private func color(_ type: String) throws -> [Double] {
        let widget = try XCTUnwrap(all(type).first)
        if type == "GtkDrawingArea" { return try Array(center(of: widget).prefix(3)) }
        var color = GdkRGBA()
        gtk_widget_get_color(widget, &color)
        return [color.red, color.green, color.blue].map { Double($0) }
    }

    func testTheInnerColorWins() throws {
        for (name, type, view) in Self.views {
            for (kind, colored) in [
                ("directly", AnyView(view.foregroundColor(Self.blue).foregroundColor(Self.red))),
                ("three", AnyView(view.foregroundColor(Self.blue).foregroundColor(Self.red).foregroundColor(Self.green))),
                ("in a Group", AnyView(Group { view.foregroundColor(Self.blue) }.foregroundColor(Self.red))),
                ("with a font between", AnyView(view.foregroundColor(Self.blue).font(.title).padding(3).foregroundColor(Self.red))),
                ("in a stack", AnyView(VStack { view.foregroundColor(Self.blue) }.foregroundColor(Self.red)))] {
                show(VStack { colored })
                XCTAssertEqual(try color(type), [0, 0, 1], "\(name) \(kind)")
                tearDown()
            }
        }
    }

    /// Either color changes, and the inner one goes away.
    func testInARebuild() throws {
        for (name, type, view) in Self.views {
            show(Changing { n in
                VStack {
                    if n < 3 {
                        view.foregroundColor(n == 1 ? Self.green : Self.blue).foregroundColor(n == 2 ? Self.green : Self.red)
                    } else {
                        view.foregroundColor(n == 3 ? Self.red : Self.green)
                    }
                }
            })
            for (n, expected) in [(0, [0, 0, 1]), (1, [0, 1, 0]), (2, [0, 0, 1]), (3, [1, 0, 0]), (4, [0, 1, 0]), (0, [0, 0, 1])] as [(Int, [Double])] {
                set(n)
                XCTAssertEqual(try color(type), expected, "\(name) \(n)")
            }
            tearDown()
        }
    }

    /// Two colors directly on a control do what the inner one alone does,
    /// whether that reaches its title or not, also while it's disabled.
    func testControls() throws {
        let text = Binding.constant("text"), on = Binding.constant(true)
        let controls: [(name: String, type: String, view: AnyView)] = [
            ("Button", "GtkLabel", AnyView(Button("text") {})),
            ("borderless Button", "GtkLabel", AnyView(Button("text") {}.buttonStyle(.borderless))),
            ("prominent Button", "GtkLabel", AnyView(Button("text") {}.buttonStyle(.borderedProminent))),
            ("Link", "GtkLabel", AnyView(Link("text", destination: "https://example.com"))),
            ("TextField", "GtkText", AnyView(TextField("prompt", text: text))),
            ("Toggle", "GtkLabel", AnyView(Toggle("text", isOn: on))),
        ]
        for (name, type, view) in controls {
            for isDisabled in [false, true] {
                show(VStack { view.foregroundColor(Self.blue) }.disabled(isDisabled))
                let inner = try color(type)
                tearDown()
                show(VStack { view.foregroundColor(Self.blue).foregroundColor(Self.red) }.disabled(isDisabled))
                XCTAssertEqual(try color(type), inner, "\(name), disabled: \(isDisabled)")
                tearDown()
            }
        }
    }

    /// A view with its own `@State` rebuilds itself under two colors.
    func testAViewThatRebuildsItself() throws {
        show(VStack {
            Changing { n in Text("text \(n)") }.foregroundColor(Self.blue).foregroundColor(Self.red)
        })
        for n in [0, 1, 2] {
            set(n)
            XCTAssertEqual(try color("GtkLabel"), [0, 0, 1], "\(n)")
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View, width: Int32 = 400) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, width, 400)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))), of: widgetPointer(window))
        gtk_window_present(window)
        // Longer than the theme's transitions of 0.2 seconds.
        settleWindows(atLeast: 0.4)
    }

    private func set(_ n: Int) {
        number?.wrappedValue = n
        settleWindows(atLeast: 0.4)
    }

    /// The widgets of a type in all windows, or in `root`.
    private func all(_ type: String, in root: Widget? = nil) -> [Widget] {
        func find(_ widget: Widget) -> [Widget] {
            var found = gtkTestWidgetTypeName(widget) == type ? [widget] : []
            var child = gtk_widget_get_first_child(widget)
            while let current = child { found += find(current); child = gtk_widget_get_next_sibling(current) }
            return found
        }
        if let root { return find(root) }
        let list = gtk_window_list_toplevels()
        defer { g_list_free(list) }
        var found: [Widget] = [], node = list
        while let current = node {
            found += find(current.pointee.data.assumingMemoryBound(to: GtkWidget.self))
            node = current.pointee.next
        }
        return found
    }

    /// What `widget` draws, as red, green, blue and alpha, premultiplied.
    private func pixels(_ widget: Widget) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let width = Int(gtk_widget_get_width(widget)), height = Int(gtk_widget_get_height(widget))
        let paintable = try XCTUnwrap(gtk_widget_paintable_new(widget)), snapshot = try XCTUnwrap(gtk_snapshot_new())
        defer { g_object_unref(gpointer(paintable)) }
        gdk_paintable_snapshot(paintable, snapshot, Double(width), Double(height))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let node = gtk_snapshot_free_to_node(snapshot) else { return (width, height, bytes) }
        defer { gsk_render_node_unref(node) }
        let renderer = try XCTUnwrap(gtk_native_get_renderer(try XCTUnwrap(gtk_widget_get_native(widget))))
        var area = graphene_rect_t()
        graphene_rect_init(&area, 0, 0, Float(width), Float(height))
        let texture = try XCTUnwrap(gsk_renderer_render_texture(renderer, node, &area))
        defer { g_object_unref(gpointer(texture)) }
        // BGRA, premultiplied.
        bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
        return (width, height, bytes)
    }

    private func center(of widget: Widget) throws -> [Double] {
        let (width, height, bytes) = try pixels(widget)
        let i = (height / 2 * width + width / 2) * 4
        return [bytes[i + 2], bytes[i + 1], bytes[i], bytes[i + 3]].map { Double($0) / 255 }
    }
}

nonisolated(unsafe) private var number: Binding<Int>?

private struct Changing<Content: View>: View {
    var isOuter = true
    @State private var n = 0
    @ViewBuilder let content: (Int) -> Content
    var body: some View {
        let _ = isOuter ? (number = $n) : ()
        content(n)
    }
}
