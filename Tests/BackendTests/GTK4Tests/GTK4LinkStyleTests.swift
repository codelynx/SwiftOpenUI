import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A `NavigationLink` follows its button style and `.disabled()` as a
/// `Button` does (#621). Real mapped windows.
final class GTK4LinkStyleTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []
    private static let styles: [ButtonStyleType] = [.automatic, .plain, .bordered, .borderedProminent, .borderless]

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    /// A link by destination and by value, titled by a string and a view.
    private func links(_ title: String) -> [(name: String, view: AnyView)] {
        [("string", AnyView(NavigationLink(title) { Text("page") })),
         ("view", AnyView(NavigationLink { Text("page") } label: { Text(title).padding(2) })),
         ("value", AnyView(NavigationLink(title, value: 1))),
         ("value, view", AnyView(NavigationLink(value: 1) { Text(title).padding(2) }))]
    }

    private func stack(_ content: some View) -> some View {
        NavigationStack { VStack { content }.navigationDestination(for: Int.self) { _ in Text("page") } }
    }

    // MARK: - The style

    func testLooksLikeAButton() throws {
        for style in Self.styles {
            var enabled: [String: [UInt8]] = [:]
            for off in [false, true] {
                show(stack(HStack {
                    Button("string") {}
                    Button {} label: { Text("view").padding(2) }
                    NavigationLink("string") { Text("page") }
                    NavigationLink { Text("page") } label: { Text("view").padding(2) }
                }.buttonStyle(style).disabled(off)))
                for title in ["string", "view"] {
                    let both = all("GtkLabel").filter { String(cString: gtk_label_get_text(OpaquePointer($0))) == title }
                        .compactMap { gtk_widget_get_ancestor($0, gtk_button_get_type()) }
                    XCTAssertEqual(both.count, 2)
                    guard both.count == 2 else { continue }
                    let (button, link) = (try pixels(both[0]), try pixels(both[1]))
                    XCTAssertEqual(link.width, button.width, "\(style) \(title)")
                    XCTAssertTrue(link.bytes == button.bytes, "\(style) \(title), disabled: \(off)")
                    if off { XCTAssertFalse(link.bytes == enabled[title], "\(style) \(title) doesn't look disabled") }
                    enabled[title] = link.bytes
                }
                tearDown()
            }
        }
    }

    /// Also with the pointer over it.
    func testAPlainLinkIsJustItsLabel() throws {
        for (name, link) in links("title") {
            show(stack(HStack { Text("around"); link.buttonStyle(.plain).padding(20) }))
            XCTAssertEqual(try inkOutsideTheLabel(), 0, name)
            let (own, around) = (try color("title"), try color("around"))
            XCTAssertEqual([own.red, own.green, own.blue, own.alpha], [around.red, around.green, around.blue, around.alpha], name)
            gtk_widget_set_state_flags(try button("title"), GTK_STATE_FLAG_PRELIGHT, 0)
            settleWindows(atLeast: 0.4)
            XCTAssertEqual(try inkOutsideTheLabel(), 0, "\(name), pointer over it")
            tearDown()
        }
    }

    func testTheStyleChangesInARebuild() throws {
        show(Changing { n in
            NavigationStack { HStack { NavigationLink("title") { Text("page") }.buttonStyle(n == 0 ? .bordered : .plain).padding(20) } }
        })
        XCTAssertGreaterThan(try inkOutsideTheLabel(), 0)
        set(1)
        XCTAssertEqual(try inkOutsideTheLabel(), 0)
        set(0)
        XCTAssertGreaterThan(try inkOutsideTheLabel(), 0)
    }

    func testInARowAndAToolbar() throws {
        for inList in [true, false] {
            let link = NavigationLink("title") { Text("page") }.buttonStyle(.plain)
            func content(_ off: Bool) -> AnyView {
                inList ? AnyView(NavigationStack { List { link.disabled(off).padding(20) } })
                    : AnyView(NavigationStack { Text("root").toolbar { ToolbarItem { link.disabled(off).padding(8) } } })
            }
            show(content(false))
            XCTAssertEqual(try inkOutsideTheLabel(), 0, "in a list: \(inList)")
            // A link in a toolbar opens nothing yet.
            if inList {
                click("title")
                XCTAssertNotNil(label("page"))
            }
            tearDown()
            show(content(true))
            XCTAssertEqual(gtk_widget_is_sensitive(try button("title")), 0, "in a list: \(inList)")
            tearDown()
        }
    }

    // MARK: - .disabled()

    func testADisabledLinkIsInsensitive() throws {
        for style in Self.styles {
            for (name, link) in links("title") {
                for around in [false, true] {
                    let message = "\(style) \(name), on the container: \(around)"
                    let content = around ? AnyView(VStack { link }.disabled(true)) : AnyView(link.disabled(true))
                    show(stack(content.buttonStyle(style)), settle: 0.1)
                    let button = try button("title")
                    XCTAssertEqual(gtk_widget_is_sensitive(button), 0, message)
                    // So Return and Space don't reach it.
                    XCTAssertEqual(gtk_widget_grab_focus(button), 0, message)
                    tearDown()
                }
            }
        }
    }

    func testDisabledInARebuild() throws {
        // On the link, and on a container around it.
        let cases = links("title").flatMap { [($0.name, $0.view, false), ($0.name + ", container", $0.view, true)] }
        for (name, link, around) in cases {
            show(Changing { n in
                NavigationStack {
                    VStack { VStack { link.disabled(!around && n == 1) }.disabled(around && n == 1) }.navigationDestination(for: Int.self) { _ in Text("page") }
                }
            })
            for n in [1, 0] {
                set(n)
                XCTAssertEqual(gtk_widget_is_sensitive(try button("title")), n == 0 ? 1 : 0, "\(name) \(n)")
            }
            click("title")
            XCTAssertNotNil(label("page"), name)
            // Its page stays when the link is disabled.
            set(1)
            XCTAssertNotNil(label("page"), name)
            XCTAssertNotEqual(gtk_widget_get_mapped(try XCTUnwrap(label("page"))), 0, name)
            XCTAssertNotEqual(gtk_widget_is_sensitive(try XCTUnwrap(label("page"))), 0, name)
            tearDown()
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View, width: Int32 = 400, settle: Double = 0.4) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, width, 400)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))), of: widgetPointer(window))
        gtk_window_present(window)
        // Longer than the theme's transitions of 0.2 seconds.
        settleWindows(atLeast: settle)
    }

    private func set(_ n: Int) {
        number?.wrappedValue = n
        settleWindows(atLeast: 0.4)
    }

    private func color(_ text: String) throws -> GdkRGBA {
        var color = GdkRGBA()
        gtk_widget_get_color(try XCTUnwrap(label(text), "no \(text)"), &color)
        return color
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
