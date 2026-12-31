import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A page has only the environment around its whole `NavigationStack`, as in
/// SwiftUI, and a link in the toolbar opens its page (#629). Real mapped windows.
final class GTK4PageEnvironmentTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    private static func page(_ name: String) -> some View {
        VStack {
            Shown(name: name)
            Button("\(name) button") {}
            NavigationLink("\(name) deeper") { Shown(name: "\(name) deep") }.environment(\.mark, "link")
        }
    }

    /// What is set in the stack: on the link, on containers, and around the destination.
    private static func root(_ link: some View, off: Bool = false) -> some View {
        VStack { link.environment(\.mark, "link").buttonStyle(.plain) }
            .navigationDestination(for: Int.self) { page("value \($0)") }
            .environment(\.mark, "container").buttonStyle(.plain).foregroundColor(Color(red: 0, green: 0, blue: 1)).disabled(off)
    }

    private static let links: [(name: String, page: String, view: AnyView)] = [
        ("destination", "page", AnyView(NavigationLink("open") { page("page") })),
        ("value", "value 1", AnyView(NavigationLink("open", value: 1))),
        ("destination in a list", "page", AnyView(List { NavigationLink("open") { page("page") } })),
        ("value in a list", "value 1", AnyView(List { NavigationLink("open", value: 1) })),
    ]

    // MARK: - Pages

    func testAPageHasTheEnvironmentAroundTheStack() throws {
        for (name, page, link) in Self.links {
            for rebuilds in [false, true] {
                show(Changing { n in
                    NavigationStack { Self.root(link) }.environment(\.mark, "stack \(n)")
                })
                click("open")
                XCTAssertNotNil(label("\(page): stack 0"), name)
                // What changes around the stack reaches the open page.
                if rebuilds { set(1) }
                let mark = rebuilds ? "stack 1" : "stack 0"
                XCTAssertNotNil(label("\(page): \(mark)"), name)
                XCTAssertNil(gtk_widget_get_ancestor(label("\(page): \(mark)"), gtk_button_get_type()))
                click("\(page) deeper")
                XCTAssertNotNil(label("\(page) deep: \(mark)"), "\(name), a page of a page")
                tearDown()
            }
        }
    }

    /// Without a host that rebuilds, the page is built by the click alone.
    func testAPageBuiltByAClick() throws {
        for (name, page, link) in Self.links {
            show(NavigationStack { Self.root(link) }.environment(\.mark, "stack"))
            click("open")
            XCTAssertNotNil(label("\(page): stack"), name)
            tearDown()
        }
    }

    func testAPageOfAPath() throws {
        var path = NavigationPath()
        path.append(1)
        show(NavigationStack(path: .constant(path)) { Self.root(Text("root")) }.environment(\.mark, "stack"))
        XCTAssertNotNil(label("value 1: stack"))
    }

    /// The button style and color in the stack aren't the page's; those around it are.
    func testTheStyleOfAPage() throws {
        for (name, page, link) in Self.links {
            for style in [ButtonStyleType.automatic, .borderless] {
                show(Changing { _ in
                    NavigationStack { Self.root(link) }.buttonStyle(style).foregroundColor(Color(red: 1, green: 0, blue: 0))
                })
                click("open")
                XCTAssertEqual(gtk_widget_has_css_class(try button("\(page) button"), "gtk-swift-borderless"), style == .borderless ? 1 : 0, name)
                var color = GdkRGBA()
                gtk_widget_get_color(try XCTUnwrap(label("\(page): none")), &color)
                XCTAssertEqual([color.red, color.green, color.blue], [1, 0, 0], name)
                tearDown()
            }
        }
    }

    /// `.disabled` in the stack leaves an open page alone; around the stack it doesn't.
    func testDisabled() throws {
        for (name, page, link) in Self.links {
            show(Changing { n in
                NavigationStack { Self.root(link, off: n == 1) }.disabled(n == 2)
            })
            click("open")
            for n in 0...2 {
                set(n)
                XCTAssertEqual(gtk_widget_is_sensitive(try button("\(page) button")), n == 2 ? 0 : 1, "\(name) \(n)")
            }
            tearDown()
        }
    }

    func testAnObjectAroundTheStack() throws {
        for (name, _, _) in Self.links.prefix(2) {
            let model = Model()
            show(Changing { n in
                NavigationStack {
                    VStack { Text("n \(n)"); if name == "value" { NavigationLink("open", value: 1) } else { NavigationLink("open") { ShowsModel() } } }
                        .navigationDestination(for: Int.self) { _ in ShowsModel() }
                }.environmentObject(model)
            })
            click("open")
            XCTAssertNotNil(label("model a"), name)
            set(1)
            XCTAssertNotNil(label("n 1"), name)
            XCTAssertNotNil(label("model a"), name)
            tearDown()
        }
    }

    // MARK: - The toolbar

    func testALinkInTheToolbarOpensItsPage() throws {
        for byValue in [false, true] {
            for hosted in [false, true] {
                let link = byValue ? AnyView(NavigationLink("tool", value: 1)) : AnyView(NavigationLink("tool") { Self.page("value 1") })
                func stack(_ mark: String) -> some View {
                    NavigationStack {
                        Self.root(Text("root")).toolbar { ToolbarItem { link.environment(\.mark, "link") } }
                    }.environment(\.mark, mark)
                }
                show(hosted ? AnyView(Changing { n in stack(n == 0 ? "stack" : "changed") }) : AnyView(stack("stack")))
                let message = "by value: \(byValue), hosted: \(hosted)"
                click("tool")
                XCTAssertNotNil(label("value 1: stack"), message)
                click("Back")
                XCTAssertNil(label("value 1: stack"), message)
                click("tool")
                XCTAssertNotNil(label("value 1: stack"), "\(message), again")
                if hosted {
                    set(1)
                    XCTAssertNotNil(label("value 1: changed"), "\(message), rebuilt")
                }
                tearDown()
            }
        }
    }

    /// A page's own toolbar has the page's environment, and its links open too.
    func testTheToolbarOfAPage() throws {
        for hosted in [false, true] {
            let stack = NavigationStack {
                Self.root(NavigationLink("open") {
                    Text("page").toolbar { ToolbarItem { HStack { Shown(name: "tool"); NavigationLink("next") { Shown(name: "second") } } } }
                })
            }.environment(\.mark, "stack")
            show(hosted ? AnyView(Changing { _ in stack }) : AnyView(stack))
            click("open")
            XCTAssertNotNil(label("tool: stack"), "hosted: \(hosted)")
            click("next")
            XCTAssertNotNil(label("second: stack"), "hosted: \(hosted)")
            tearDown()
        }
    }

    func testALinkInTheToolbarWithAPath() throws {
        show(WithPath())
        click("tool")
        XCTAssertNotNil(label("value 1: stack"))
        XCTAssertNotNil(label("count 1"))
        click("Back")
        XCTAssertNil(label("value 1: stack"))
        XCTAssertNotNil(label("count 0"))
    }

    /// A view that rebuilt by its own state, in the toolbar, in the root and on a page.
    func testLinksOfAViewThatRebuiltItself() throws {
        for place in ["toolbar", "root", "page"] {
            show(NavigationStack {
                VStack {
                    Text("root")
                    if place == "root" { Changing { n in NavigationLink("link \(n)") { Shown(name: "page") } } }
                    if place == "page" { NavigationLink("open") { Changing { n in NavigationLink("link \(n)") { Shown(name: "page") } } } }
                }.toolbar { ToolbarItem { if place == "toolbar" { Changing { n in NavigationLink("link \(n)") { Shown(name: "page") } } } } }
            }.environment(\.mark, "stack"))
            if place == "page" { click("open") }
            set(1)
            click("link 1")
            XCTAssertNotNil(label("page: stack"), place)
            tearDown()
        }
    }

    /// The stack keeps its toolbar's widgets, so a link there must not keep it.
    func testALinkInTheToolbarDoesntKeepTheStack() throws {
        show(NavigationStack { Text("root").toolbar { ToolbarItem { NavigationLink("tool") { Text("page") } } } })
        let stack = try XCTUnwrap(all("GtkStack").first)
        weak var context = Unmanaged<GTKNavigationContext>.fromOpaque(try XCTUnwrap(g_object_get_data(
            UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self), "nav-context"))).takeUnretainedValue()
        XCTAssertNotNil(context)
        tearDown()
        XCTAssertNil(context)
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

    private func set(_ n: Int) {
        number?.wrappedValue = n
        settleWindows(atLeast: 0.4)
    }
}

private struct MarkKey: EnvironmentKey { static let defaultValue = "none" }

extension EnvironmentValues {
    fileprivate var mark: String {
        get { self[MarkKey.self] }
        set { self[MarkKey.self] = newValue }
    }
}

private struct Shown: View {
    let name: String
    @Environment(\.mark) private var mark
    var body: some View { Text("\(name): \(mark)") }
}

private struct WithPath: View {
    @State private var path = NavigationPath()
    var body: some View {
        VStack {
            Text("count \(path.count)")
            NavigationStack(path: $path) {
                Text("root").navigationDestination(for: Int.self) { Shown(name: "value \($0)") }
                    .toolbar { ToolbarItem { NavigationLink("tool", value: 1) } }
            }.environment(\.mark, "stack")
        }
    }
}

private final class Model: SwiftOpenUI.ObservableObject { let name = "model a" }

private struct ShowsModel: View {
    @EnvironmentObject private var model: Model
    var body: some View { Text(model.name) }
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
