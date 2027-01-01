import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A color on a container colors the titles of the buttons and links in it,
/// as in SwiftUI (#622). Real mapped windows.
final class GTK4ButtonColorTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []
    private static let red = Color(red: 1, green: 0, blue: 0), blue = Color(red: 0, green: 0, blue: 1)
    private static let styles: [ButtonStyleType] = [.automatic, .plain, .bordered]

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        setDark(false)
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    /// Buttons and links, titled by a string and by a view.
    @ViewBuilder private func buttons() -> some View {
        Button("string") {}
        Button {} label: { Text("view").padding(2) }
        NavigationLink("link") { Text("page") }
        NavigationLink { Text("page") } label: { Text("link view").padding(2) }
    }

    private static let titles = ["string", "view", "link", "link view"]

    // MARK: - The nearest color wins

    func testAColorOnAContainer() throws {
        for style in Self.styles {
            show(NavigationStack { VStack { buttons() }.buttonStyle(style).foregroundColor(Self.red) })
            for title in Self.titles { try assertColor(title, rgba(1, 0, 0), 1, "\(style)") }
            tearDown()
        }
    }

    func testTheNearestColorWins() throws {
        for style in Self.styles {
            show(NavigationStack {
                VStack {
                    VStack { buttons() }.foregroundColor(Self.blue)
                    Button("on the button") {}.foregroundColor(Self.blue)
                    Button("twice") {}.foregroundColor(Self.blue).foregroundColor(Self.red)
                    Button {} label: { Text("on the label").foregroundColor(Self.blue) }.foregroundColor(Self.red)
                    NavigationLink("on the link") { Text("page") }.foregroundColor(Self.blue)
                    NavigationLink { Text("page") } label: { Text("on its label").foregroundColor(Self.blue) }
                }.buttonStyle(style).foregroundColor(Self.red)
            })
            for title in Self.titles + ["on the button", "twice", "on the label", "on the link", "on its label"] {
                try assertColor(title, rgba(0, 0, 1), 1, "\(style)")
            }
            tearDown()
        }
    }

    func testOtherStylesStay() throws {
        show(VStack {
            Button("prominent") {}.buttonStyle(.borderedProminent)
            Button("off") {}.buttonStyle(.borderedProminent).disabled(true)
            Button("borderless") {}.buttonStyle(.borderless).disabled(true)
        }.foregroundColor(Self.red))
        try assertColor("prominent", rgba(1, 1, 1), 1)
        try assertColor("off", rgba(1, 1, 1), 0.7)
        try assertColor("borderless", rgba(1, 0, 0), 1)
    }

    /// Lists and lazy stacks have a text color or hosts of their own.
    func testInAList() throws {
        for lazy in [false, true] {
            show(Changing { n in
                (lazy ? AnyView(ScrollView { LazyVStack { ForEach(0..<2) { Button("row \($0)") {}.buttonStyle(.plain) } } })
                    : AnyView(List { ForEach(0..<2) { Button("row \($0)") {}.buttonStyle(.plain) } }))
                    .foregroundColor(n == 0 ? Self.red : Self.blue)
            })
            for row in 0..<2 { try assertColor("row \(row)", rgba(1, 0, 0), 1, "lazy: \(lazy)") }
            set(1)
            for row in 0..<2 { try assertColor("row \(row)", rgba(0, 0, 1), 1, "lazy: \(lazy)") }
            tearDown()
        }
    }

    // MARK: - Disabled

    func testDisabledTitlesAreFaded() throws {
        for style in Self.styles {
            for dark in [false, true] {
                setDark(dark)
                show(NavigationStack {
                    VStack {
                        buttons()
                        Button("on the button") {}.foregroundColor(Self.red)
                        Button {} label: { Text("on the label").foregroundColor(Self.blue) }
                        NavigationLink { Text("page") } label: { Text("on its label").foregroundColor(Self.blue) }
                    }.buttonStyle(style).foregroundColor(Self.red).disabled(true)
                })
                for title in Self.titles + ["on the button"] { try assertColor(title, rgba(1, 0, 0), 0.5, "\(style)") }
                for title in ["on the label", "on its label"] {
                    try assertColor(title, rgba(0, 0, 1), style == .plain ? 0.5 : 1, "\(style)")
                }
                tearDown()
            }
        }
    }

    func testDisabledInARebuild() throws {
        for style in Self.styles {
            show(Changing { n in
                NavigationStack { VStack { self.buttons() }.buttonStyle(style).foregroundColor(Self.red).disabled(n == 1) }
            })
            for (n, strength) in [(1, 0.5), (0, 1)] {
                set(n)
                for title in Self.titles { try assertColor(title, rgba(1, 0, 0), strength, "\(style)") }
            }
            tearDown()
        }
    }

    func testAButtonInTheLabelIsFadedOnce() throws {
        for outer in Self.styles {
            for inner in Self.styles {
                show(Button {} label: { Button("inner") {}.buttonStyle(inner) }.buttonStyle(outer).foregroundColor(Self.red).disabled(true))
                try assertColor("inner", rgba(1, 0, 0), 0.5, "\(inner) in \(outer)")
                tearDown()
            }
        }
    }

    /// Faded once: the theme fades a disabled icon by itself.
    func testIconsAndShapesAreFadedOnce() throws {
        func ink(_ type: String, _ view: some View, off: Bool) throws -> Double {
            show(VStack { view }.buttonStyle(.plain).disabled(off))
            defer { tearDown() }
            let bytes = try pixels(XCTUnwrap(all(type).first)).bytes
            return stride(from: 3, to: bytes.count, by: 4).reduce(0) { $0 + Double(bytes[$1]) }
        }
        let icon = Label("title", systemImage: "edit-find-symbolic"), shape = Rectangle().frame(width: 20, height: 20)
        for (name, type, view) in [
            ("icon", "GtkImage", AnyView(VStack { Button {} label: { icon } }.foregroundColor(Self.red))),
            ("icon, on the label", "GtkImage", AnyView(Button {} label: { icon.foregroundColor(Self.red) })),
            ("shape", "GtkDrawingArea", AnyView(VStack { Button {} label: { shape } }.foregroundColor(Self.red))),
            ("shape, on the label", "GtkDrawingArea", AnyView(Button {} label: { shape.foregroundColor(Self.red) }))] {
            let on = try ink(type, view, off: false)
            XCTAssertGreaterThan(on, 0, name)
            XCTAssertEqual(try ink(type, view, off: true) / on, 0.5, accuracy: 0.03, name)
        }
    }

    // MARK: - Rebuilds

    func testAColorThatChanges() throws {
        let theme = try themeColor(off: false)
        for style in Self.styles {
            show(Changing { n in
                NavigationStack {
                    if n < 2 {
                        VStack { self.buttons() }.buttonStyle(style).foregroundColor(n == 0 ? Self.red : Self.blue)
                    } else {
                        VStack { self.buttons() }.buttonStyle(style)
                    }
                }
            })
            for title in Self.titles { try assertColor(title, rgba(1, 0, 0), 1, "\(style)") }
            set(1)
            for title in Self.titles { try assertColor(title, rgba(0, 0, 1), 1, "\(style)") }
            set(2)
            for title in Self.titles { XCTAssertEqual(try color(title).blue, theme.blue, accuracy: 0.01, "\(style)") }
            tearDown()
        }
    }

    // MARK: - No color

    func testWithoutAColorTheThemesIsUsed() throws {
        for dark in [false, true] {
            setDark(dark)
            for style in Self.styles {
                for off in [false, true] {
                    let theme = try themeColor(off: off)
                    show(VStack { Button("string") {}; Button {} label: { Text("view") } }.buttonStyle(style).disabled(off))
                    for title in ["string", "view"] { try assertColor(title, theme, 1, "\(style), dark: \(dark), off: \(off)") }
                    tearDown()
                    setDark(dark)
                }
            }
        }
    }

    /// Of a button by GTK alone.
    private func themeColor(off: Bool) throws -> GdkRGBA {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        defer { gtk_window_destroy(window) }
        let button = gtk_button_new_with_label("theme")!
        gtk_widget_set_sensitive(button, off ? 0 : 1)
        gtk_window_set_child(window, button)
        gtk_window_present(window)
        settleWindows(atLeast: 0.4)
        return try color("theme")
    }

    // MARK: - Elsewhere

    /// Not from outside a menu or a title bar, but from outside a sheet or a
    /// popover (#694).
    func testFromOutside() throws {
        let theme = try themeColor(off: false)
        show(NavigationStack {
            VStack { Menu("menu") { Button("item") {}.buttonStyle(.plain) }; Button("root") {} }
                .toolbar { ToolbarItem { Button("tool") {}.buttonStyle(.plain) } }
        }.foregroundColor(Self.red))
        try assertColor("root", rgba(1, 0, 0), 1)
        for title in ["item", "tool"] { try assertColor(title, theme, 1) }
        tearDown()
        for sheet in [true, false] {
            let content = VStack { Button("inside") {}.buttonStyle(.plain); Button("own") {}.foregroundColor(Self.blue) }
            let root = Text("under")
            // With a host, as in an app: it closes the sheet with its window.
            show(Changing { _ in
                (sheet ? AnyView(root.sheet(isPresented: Binding.constant(true)) { content })
                    : AnyView(root.popover(isPresented: Binding.constant(true)) { content })).foregroundColor(Self.red)
            })
            settleWindows(atLeast: 0.5)
            try assertColor("inside", rgba(1, 0, 0), 1, "sheet: \(sheet)")
            try assertColor("own", rgba(0, 0, 1), 1, "sheet: \(sheet)")
            tearDown()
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

    private func setDark(_ dark: Bool) {
        guard let settings = gtk_settings_get_default() else { return }
        var value = GValue()
        g_value_init(&value, GType(5 << 2)) // G_TYPE_BOOLEAN
        g_value_set_boolean(&value, dark ? 1 : 0)
        g_object_set_property(UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self),
                              "gtk-application-prefer-dark-theme", &value)
        g_value_unset(&value)
    }

    private func rgba(_ red: Float, _ green: Float, _ blue: Float) -> GdkRGBA { GdkRGBA(red: red, green: green, blue: blue, alpha: 1) }

    private func color(_ text: String) throws -> GdkRGBA {
        var color = GdkRGBA()
        gtk_widget_get_color(try XCTUnwrap(label(text), "no \(text)"), &color)
        return color
    }

    private func assertColor(_ text: String, _ base: GdkRGBA, _ strength: Double, _ message: String = "", line: UInt = #line) throws {
        let color = try color(text)
        for (part, expected) in [(color.red, base.red), (color.green, base.green), (color.blue, base.blue),
                                 (color.alpha, base.alpha * Float(strength))] {
            XCTAssertEqual(part, expected, accuracy: 0.01, "\(text): \(color), \(message)", line: line)
        }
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

    private func label(_ text: String) -> Widget? {
        all("GtkLabel").first { String(cString: gtk_label_get_text(OpaquePointer($0))) == text }
    }

    /// What `widget` draws, as red, green, blue and alpha, premultiplied; with
    /// `margin` points around it.
    private func pixels(_ widget: Widget, margin: Int = 0) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let width = Int(gtk_widget_get_width(widget)) + 2 * margin, height = Int(gtk_widget_get_height(widget)) + 2 * margin
        let paintable = try XCTUnwrap(gtk_widget_paintable_new(widget)), snapshot = try XCTUnwrap(gtk_snapshot_new())
        defer { g_object_unref(gpointer(paintable)) }
        gdk_paintable_snapshot(paintable, snapshot, Double(width - 2 * margin), Double(height - 2 * margin))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let node = gtk_snapshot_free_to_node(snapshot) else { return (width, height, bytes) }
        defer { gsk_render_node_unref(node) }
        let renderer = try XCTUnwrap(gtk_native_get_renderer(try XCTUnwrap(gtk_widget_get_native(widget))))
        var area = graphene_rect_t()
        graphene_rect_init(&area, Float(-margin), Float(-margin), Float(width), Float(height))
        let texture = try XCTUnwrap(gsk_renderer_render_texture(renderer, node, &area))
        defer { g_object_unref(gpointer(texture)) }
        // BGRA, premultiplied.
        bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
        return (width, height, bytes)
    }

}

nonisolated(unsafe) private var number: Binding<Int>?

private struct Changing<Content: View>: View {
    @State private var n = 0
    @ViewBuilder let content: (Int) -> Content
    var body: some View {
        let _ = number = $n
        content(n)
    }
}
