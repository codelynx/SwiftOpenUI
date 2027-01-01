import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.buttonStyle(.borderless)` as SwiftUI has it on macOS (#609): just the
/// label, at half the strength of the text around it, a quarter when disabled;
/// a color replaces that and stays as strong. Real mapped windows.
final class GTK4BorderlessButtonTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        setDark(false)
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    private static let red = Color(red: 1, green: 0, blue: 0), blue = Color(red: 0, green: 0, blue: 1)

    // MARK: - 1. Titles

    func testTheLabelIsDimmed() throws {
        var around: [Bool: GdkRGBA] = [:]
        for dark in [false, true] {
            setDark(dark)
            show(VStack {
                Text("around")
                Button("string") {}
                Button("string off") {}.disabled(true)
                Button {} label: { Text("view").padding(4) }
                Button {} label: { HStack { Text("view off"); Text("two") } }.disabled(true)
            }.buttonStyle(.borderless))
            around[dark] = try color("around")
            for (title, strength) in [("string", 0.5), ("string off", 0.25), ("view", 0.5), ("view off", 0.25), ("two", 0.25)] {
                try assertColor(title, try color("around"), strength, "dark: \(dark)")
            }
            tearDown()
        }
        XCTAssertNotEqual(around[false]?.red, around[true]?.red, "the theme didn't change")
    }

    /// Also when the theme changes while it's shown.
    func testFollowsTheTheme() throws {
        show(VStack {
            Text("around"); Button("title") {}; Button {} label: { Rectangle().frame(width: 40, height: 40) }
        }.buttonStyle(.borderless))
        XCTAssertLessThan(try center(of: XCTUnwrap(all("GtkDrawingArea").first))[0], 0.2)
        setDark(true)
        settleWindows(atLeast: 0.4)
        let text = try color("around")
        XCTAssertGreaterThan(text.red, 0.5)
        try assertColor("title", text, 0.5)
        assertClose(try center(of: XCTUnwrap(all("GtkDrawingArea").first)),
                    [text.red, text.green, text.blue, 1].map { Double($0) * 0.5 }, "the shape")
    }

    func testDisabledInARebuild() throws {
        show(Changing { n in
            VStack { Text("around"); Button("title") {}.buttonStyle(.borderless).disabled(n == 1) }
        })
        for (n, strength) in [(0, 0.5), (1, 0.25), (2, 0.5)] {
            set(n)
            try assertColor("title", try color("around"), strength, "\(n)")
        }
    }

    // MARK: - 2. Colors

    func testAColorReplacesTheDimming() throws {
        for off in [false, true] {
            show(VStack {
                Button("outside") {}.buttonStyle(.borderless).foregroundColor(Self.red)
                Button {} label: { Text("on the label").foregroundColor(Self.blue) }.buttonStyle(.borderless)
                Button {} label: {
                    HStack { Text("one").foregroundColor(Self.blue); Text("other") }
                }.buttonStyle(.borderless)
                Button {} label: { VStack { Text("both").foregroundColor(Self.blue) } }
                    .buttonStyle(.borderless).foregroundColor(Self.red)
                VStack { HStack { Button {} label: { Text("around it").padding(2) } } }
                    .buttonStyle(.borderless).foregroundColor(Self.red)
                Text("around")
            }.disabled(off))
            try assertColor("outside", rgba(1, 0, 0), 1, "off: \(off)")
            try assertColor("on the label", rgba(0, 0, 1), 1, "off: \(off)")
            try assertColor("one", rgba(0, 0, 1), 1, "off: \(off)")
            try assertColor("other", try color("around"), off ? 0.25 : 0.5, "off: \(off)")
            try assertColor("both", rgba(0, 0, 1), 1, "off: \(off)")
            try assertColor("around it", rgba(1, 0, 0), 1, "off: \(off)")
            tearDown()
        }
    }

    func testAColorThatChanges() throws {
        show(Changing { n in
            VStack {
                Text("around")
                Button("direct") {}.buttonStyle(.borderless).foregroundColor(n == 1 ? Self.blue : Self.red)
                VStack { Button("in a stack") {} }.buttonStyle(.borderless).foregroundColor(n == 1 ? Self.blue : Self.red)
                if n == 2 {
                    Button("only then") {}.buttonStyle(.borderless)
                } else {
                    Button("only then") {}.buttonStyle(.borderless).foregroundColor(Self.red)
                }
            }
        })
        for n in [0, 1, 2] {
            set(n)
            for title in ["direct", "in a stack"] {
                try assertColor(title, n == 1 ? rgba(0, 0, 1) : rgba(1, 0, 0), 1, "\(n)")
            }
            if n == 2 { try assertColor("only then", try color("around"), 0.5) } else { try assertColor("only then", rgba(1, 0, 0), 1) }
        }
    }

    /// Bare shapes have the label's color, dimmed or set; a filled one its own.
    func testShapesInTheLabel() throws {
        for off in [false, true] {
            for dark in [false, true] {
                setDark(dark)
                func pixel(_ button: some View) throws -> [Double] {
                    show(VStack { Text("around"); button }.buttonStyle(.borderless).disabled(off))
                    defer { tearDown(); setDark(dark) }
                    return try center(of: XCTUnwrap(all("GtkDrawingArea").first))
                }
                show(Text("around")); let text = try color("around"); tearDown(); setDark(dark)
                let shape = Rectangle().frame(width: 40, height: 40)
                let strength = off ? 0.25 : 0.5
                let expected = [Double(text.red), Double(text.green), Double(text.blue)].map { $0 * strength } + [strength]
                assertClose(try pixel(Button {} label: { shape }), expected, "off: \(off), dark: \(dark)")
                assertClose(try pixel(Button {} label: { shape }.foregroundColor(Self.red)), [1, 0, 0, 1], "outside, off: \(off)")
                assertClose(try pixel(Button {} label: { shape.foregroundColor(Self.blue) }), [0, 0, 1, 1], "on it, off: \(off)")
                assertClose(try pixel(Button {} label: { Rectangle().fill(Self.blue).frame(width: 40, height: 40) }), [0, 0, 1, 1], "filled")
            }
        }
    }

    /// Outside such a label a bare shape is drawn as before.
    func testOtherShapesAreNotDimmed() throws {
        for style in [ButtonStyleType.plain, .borderless] {
            show(VStack { Rectangle().frame(width: 40, height: 40); Button("title") {} }.buttonStyle(style))
            assertClose(try center(of: XCTUnwrap(all("GtkDrawingArea").first)), [0, 0, 0, 1], "\(style)")
            tearDown()
        }
        show(Button {} label: { Rectangle().frame(width: 40, height: 40) }.buttonStyle(.plain))
        assertClose(try center(of: XCTUnwrap(all("GtkDrawingArea").first)), [0, 0, 0, 1], "in a plain button")
    }

    /// The theme fades a disabled icon by itself: not on top of the dimming,
    /// and not at all with a color.
    func testIconsInTheLabel() throws {
        func icon(_ label: some View, off: Bool) throws -> [UInt8] {
            show(Button {} label: { label }.buttonStyle(.borderless).disabled(off))
            defer { tearDown() }
            let bytes = try pixels(XCTUnwrap(all("GtkImage").first)).bytes
            XCTAssertGreaterThan(bytes.max() ?? 0, 0, "no icon")
            return bytes
        }
        let label = Label("title", systemImage: "edit-find-symbolic")
        XCTAssertEqual(try icon(label.foregroundColor(Self.red), off: true), try icon(label.foregroundColor(Self.red), off: false))
        func alpha(_ bytes: [UInt8]) -> Double { stride(from: 3, to: bytes.count, by: 4).reduce(0) { $0 + Double(bytes[$1]) } }
        XCTAssertEqual(alpha(try icon(label, off: true)) / alpha(try icon(label, off: false)), 0.5, accuracy: 0.03)
    }

    /// A popover on the button isn't its label.
    func testAPopoverOnTheButton() throws {
        let open = Binding.constant(true)
        show(VStack {
            Button("button") {}.popover(isPresented: open) {
                VStack { Text("text"); Button("on") {}; Button("off") {}.disabled(true); Rectangle().frame(width: 40, height: 40) }
            }
        }.buttonStyle(.borderless).foregroundColor(Self.red))
        settleWindows(atLeast: 0.3)
        try assertColor("button", rgba(1, 0, 0), 1)
        try assertColor("on", try color("text"), 0.5)
        try assertColor("off", try color("text"), 0.25)
        // Not in a borderless label: as before.
        assertClose(try center(of: XCTUnwrap(all("GtkDrawingArea").first)), [1, 0, 0, 1], "the shape")
    }

    /// The theme gives lists a text color of their own.
    func testAColorOutsideAList() throws {
        for lazy in [false, true] {
            func rows(_ colored: Bool) -> AnyView {
                let row = HStack { Text("text"); Button("row") {}; Button {} label: { Rectangle().frame(width: 20, height: 20) } }
                let list = lazy ? AnyView(LazyVStack { ForEach(0..<1) { _ in row } }) : AnyView(List { row })
                return AnyView(colored ? AnyView(list.foregroundColor(Self.red)) : list)
            }
            show(rows(true).buttonStyle(.borderless))
            try assertColor("row", rgba(1, 0, 0), 1, "lazy: \(lazy)")
            assertClose(try center(of: XCTUnwrap(all("GtkDrawingArea").first)), [1, 0, 0, 1], "lazy: \(lazy)")
            tearDown()
            show(rows(false).buttonStyle(.borderless))
            try assertColor("row", try color("text"), 0.5, "lazy: \(lazy)")
            tearDown()
        }
    }

    /// Its texts don't get the color either: they aren't in the stack, and a
    /// menu's popover has the theme's.
    func testAColorOutsideATitleBarOrMenu() throws {
        let tools = HStack { Text("tool text"); Button("tool") {} }
        show(NavigationStack {
            VStack {
                Menu("menu") { Text("menu text"); Button("item") {}; Button("item off") {}.disabled(true) }
                // Its own style: a pushed page's items don't get the one around the stack.
                NavigationLink("link") {
                    Text("page").toolbar {
                        ToolbarItem { HStack { Text("page tool text"); Button("page tool") {}.buttonStyle(.borderless) } }
                    }
                }
            }.toolbar { ToolbarItem { tools } }
        }.buttonStyle(.borderless).foregroundColor(Self.red))
        try assertColor("tool", try color("tool text"), 0.5)
        try assertColor("item", try color("menu text"), 0.5)
        try assertColor("item off", try color("menu text"), 0.25)
        try assertColor("link", rgba(1, 0, 0), 1)
        click("link")
        try assertColor("page tool", try color("page tool text"), 0.5)
    }

    /// Another style's icon in a popover on the button fades as ever.
    func testAnotherStylesIconInAPopover() throws {
        func icon(_ style: ButtonStyleType) throws -> [UInt8] {
            show(Button("button") {}.popover(isPresented: Binding.constant(true)) {
                Button {} label: { Label("x", systemImage: "edit-find-symbolic") }.buttonStyle(.bordered).disabled(true)
            }.buttonStyle(style))
            settleWindows(atLeast: 0.3)
            defer { tearDown() }
            return try pixels(XCTUnwrap(all("GtkImage").first)).bytes
        }
        XCTAssertEqual(try icon(.borderless), try icon(.plain))
    }

    /// A color around a stack is its pages' too.
    func testAColorAroundANavigationStack() throws {
        for colored in [false, true] {
            let stack = NavigationStack {
                VStack {
                    Button("root") {}
                    NavigationLink("link") { VStack { Text("text"); Button("page") {} } }
                }
            }.buttonStyle(.borderless)
            show(colored ? AnyView(stack.foregroundColor(Self.red)) : AnyView(stack))
            if colored { try assertColor("root", rgba(1, 0, 0), 1) }
            click("link")
            try assertColor("page", try color("text"), colored ? 1 : 0.5, "\(colored)")
            if colored { try assertColor("text", rgba(1, 0, 0), 1) }
            tearDown()
        }
    }

    /// A button in the label isn't dimmed twice.
    func testAButtonInTheLabel() throws {
        for (outer, inner, strength) in [(false, false, 0.5), (false, true, 0.25), (true, true, 0.25)] {
            show(VStack {
                Text("around")
                Button {} label: { HStack { Text("outer"); Button("inner") {}.disabled(inner) } }.disabled(outer)
            }.buttonStyle(.borderless))
            try assertColor("inner", try color("around"), strength, "\(outer) \(inner)")
            tearDown()
        }
        show(Button {} label: { Button("inner") {}.disabled(true) }.buttonStyle(.borderless).foregroundColor(Self.red))
        try assertColor("inner", rgba(1, 0, 0), 1)
    }

    // MARK: - 3. No border or background, also from a rebuild

    func testOnlyTheLabelIsDrawn() throws {
        show(Changing { n in
            HStack { Button("title") {}.buttonStyle(n == 0 ? .bordered : .borderless).padding(20) }
        })
        XCTAssertGreaterThan(try inkOutsideTheLabel(), 0, "a bordered button has a border")
        set(1)
        XCTAssertEqual(try inkOutsideTheLabel(), 0)
        let label = try XCTUnwrap(label("title")), button = try XCTUnwrap(gtk_widget_get_parent(label))
        XCTAssertEqual(gtk_widget_get_width(button), gtk_widget_get_width(label))
        XCTAssertEqual(gtk_widget_get_height(button), gtk_widget_get_height(label))
        XCTAssertEqual(try color("title").alpha, 0.5, accuracy: 0.01)
        set(0)
        XCTAssertGreaterThan(try inkOutsideTheLabel(), 0)
        XCTAssertEqual(try color("title").alpha, 1, accuracy: 0.01)
    }

    func testLongTitlesWrap() throws {
        let long = "The quick brown fox jumps over the lazy dog, again and again and again"
        func lines(_ view: some View) throws -> Int32 {
            show(NavigationStack { VStack { view } }, width: 200)
            defer { tearDown() }
            return pango_layout_get_line_count(gtk_label_get_layout(OpaquePointer(try XCTUnwrap(label(long)))))
        }
        for style in [ButtonStyleType.bordered, .plain, .borderless] {
            for (name, view) in [("string", AnyView(Button(long) {})), ("view", AnyView(Button {} label: { Text(long).padding(2) })),
                                 ("link", AnyView(NavigationLink(long) { Text("page") })),
                                 ("link view", AnyView(NavigationLink { Text("page") } label: { Text(long).padding(2) }))] {
                let count = try lines(view.buttonStyle(style))
                if style == .bordered { XCTAssertEqual(count, 1, name) } else { XCTAssertGreaterThan(count, 1, "\(style) \(name)") }
            }
        }
    }

    func testANavigationLinkIsDimmedAndOpens() throws {
        show(NavigationStack {
            VStack {
                Text("around"); NavigationLink("link") { Text("page") }
                NavigationLink("off") { Text("page") }.disabled(true)
            }.buttonStyle(.borderless)
        })
        try assertColor("link", try color("around"), 0.5)
        try assertColor("off", try color("around"), 0.25)
        XCTAssertEqual(gtk_widget_is_sensitive(try button("off")), 0)
        click("link")
        XCTAssertNotNil(label("page"))
    }

    // MARK: - 4. Click, focus and keys

    func testClickFocusAndKeys() throws {
        for style in [ButtonStyleType.plain, .borderless] {
            for custom in [false, true] {
                var taps = 0
                let name = "\(style), custom: \(custom)"
                show(VStack {
                    if custom { Button { taps += 1 } label: { Text("title").padding(6) } } else { Button("title") { taps += 1 } }
                }.buttonStyle(style).padding(30))
                click("title")
                XCTAssertEqual(taps, 1, name)
                let button = try button("title")
                XCTAssertNotEqual(gtk_widget_grab_focus(button), 0, name)
                // What GTK does for Return and Space on the focused button.
                XCTAssertNotEqual(gtk_widget_activate(button), 0, name)
                settleWindows(atLeast: 0.5)
                XCTAssertEqual(taps, 2, name)
                // A plain one with a view for its label shows no outline, as before.
                if style == .borderless { XCTAssertTrue(try showsFocus(button), name) }
                tearDown()
            }
        }
    }

    // MARK: - 5. Places

    func testInAToolbarARowAndAStack() throws {
        show(NavigationStack {
            VStack {
                List { HStack { Text("in the row"); Button("row") {} } }
                HStack { Text("in the stack"); Button("stack") {} }
            }
            .buttonStyle(.borderless)
            .toolbar { ToolbarItem { Button("tool") {}.buttonStyle(.borderless) } }
        })
        try assertColor("row", try color("in the row"), 0.5)
        try assertColor("stack", try color("in the stack"), 0.5)
        XCTAssertEqual(try color("tool").alpha, 0.5, accuracy: 0.01)
    }

    /// A color set outside a sheet or popover isn't its texts' color, nor
    /// its buttons'; one set in it is.
    func testInASheetAndAPopover() throws {
        let open = Binding.constant(true)
        let content = VStack {
            Text("text"); Button("button") {}; VStack { Button("colored") {} }.foregroundColor(Self.blue)
        }.buttonStyle(.borderless)
        for (name, view) in [("sheet", AnyView(VStack { Text("under").sheet(isPresented: open) { content } })),
                             ("popover", AnyView(VStack { Text("under").popover(isPresented: open) { content } }))] {
            // With a host, as in an app: it closes the sheet with its window.
            show(Changing { _ in view.foregroundColor(Self.red) })
            settleWindows(atLeast: 0.3)
            XCTAssertNotEqual(try color("text").red, 1, name)
            try assertColor("button", try color("text"), 0.5, name)
            try assertColor("colored", rgba(0, 0, 1), 1, name)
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

    private func assertClose(_ a: [Double], _ b: [Double], _ message: String, line: UInt = #line) {
        XCTAssertTrue(zip(a, b).allSatisfy { abs($0 - $1) < 0.02 }, "\(a) isn't \(b): \(message)", line: line)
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

    private func button(_ title: String) throws -> Widget {
        try XCTUnwrap(gtk_widget_get_ancestor(try XCTUnwrap(label(title), "no \(title)"), gtk_button_get_type()))
    }

    private func click(_ title: String) {
        guard let button = try? button(title) else { return XCTFail("no \(title)") }
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
        settleWindows(atLeast: 0.5)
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

    private func center(of widget: Widget) throws -> [Double] {
        let (width, height, bytes) = try pixels(widget)
        let i = (height / 2 * width + width / 2) * 4
        return [bytes[i + 2], bytes[i + 1], bytes[i], bytes[i + 3]].map { Double($0) / 255 }
    }

    /// How many pixels the button draws beyond what its label does, also
    /// around it (a shadow).
    private func inkOutsideTheLabel() throws -> Int {
        let button = try button("title"), label = try XCTUnwrap(label("title"))
        let margin = 6, all = try pixels(button, margin: margin), own = try pixels(label)
        var origin = graphene_point_t(x: 0, y: 0), place = graphene_point_t(), bounds = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_point(label, button, &origin, &place), 0)
        XCTAssertNotEqual(gtk_widget_compute_bounds(button, button, &bounds), 0)
        let left = Int(place.x - bounds.origin.x) + margin, top = Int(place.y - bounds.origin.y) + margin
        var count = 0
        for y in 0..<all.height {
            for x in 0..<all.width where all.bytes[(y * all.width + x) * 4 + 3] > 0 {
                let (lx, ly) = (x - left, y - top)
                if (0..<own.width).contains(lx), (0..<own.height).contains(ly) { continue }
                count += 1
            }
        }
        return count
    }

    /// Whether the focus by the keyboard changes what `button` draws.
    private func showsFocus(_ button: Widget) throws -> Bool {
        let window = try XCTUnwrap(windows.last)
        gtk_window_set_focus_visible(window, 0)
        settleWindows(atLeast: 0.5)
        let before = try pixels(button, margin: 6).bytes
        gtk_window_set_focus_visible(window, 1)
        settleWindows(atLeast: 0.5)
        return try pixels(button, margin: 6).bytes != before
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
