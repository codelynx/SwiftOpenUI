import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A `NavigationStack` in a `NavigationSplitView` shows its own title bar, and
/// a page's toolbar items are freed with it (#641). Real mapped windows.
final class GTK4SplitViewToolbarTests: XCTestCase {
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

    /// A stack whose page opens from its toolbar.
    private static func stack(_ name: String = "root") -> some View {
        NavigationStack {
            Text("\(name) text").navigationTitle(name).toolbar {
                ToolbarItem { NavigationLink("open") {
                    Text("page text").navigationTitle("page").toolbar { ToolbarItem { Shown(name: "page item") } }
                } }
                ToolbarItem(placement: .navigation) { Shown(name: "\(name) item") }
            }
        }
    }

    private static func splitViews(_ detail: some View) -> [(name: String, view: AnyView)] {
        [("two columns", AnyView(NavigationSplitView { Text("sidebar") } detail: { detail })),
         ("three columns", AnyView(NavigationSplitView { Text("sidebar") } content: { Text("content") } detail: { detail })),
         ("no split view", AnyView(detail))]
    }

    func testTheStacksTitleAndItems() throws {
        for (name, view) in Self.splitViews(Self.stack()) {
            show(Changing { _ in view.environment(\.mark, "around") })
            let root = ["root", "root item: around", "open"].sorted(), page = ["page", "page item: around", "Back"].sorted()
            for _ in 0..<2 {
                XCTAssertEqual(try bar(), root, name)
                click("open")
                XCTAssertNotNil(label("page text"), name)
                XCTAssertEqual(try bar(), page, name)
                // A rebuild with the page open.
                set((number?.wrappedValue ?? 0) + 1)
                XCTAssertEqual(try bar(), page, "\(name), rebuilt")
                click("Back")
                XCTAssertEqual(try bar(), root, "\(name), back")
            }
            tearDown()
        }
    }

    /// The stack builds its items, and nothing else does.
    func testItemsAreBuiltOnce() throws {
        for (name, view) in Self.splitViews(NavigationStack {
            Text("root").toolbar { ToolbarItem { Counted() } }
        }) {
            builds = 0
            show(view)
            XCTAssertEqual(builds, 1, name)
            tearDown()
        }
    }

    /// Without a stack in the detail, its items have a bar of their own, as before.
    func testNoStackInTheDetail() throws {
        let detail = Text("detail").toolbar { ToolbarItem { Shown(name: "item") } }
        for sidebar in [AnyView(Text("sidebar")), AnyView(Self.stack("side"))] {
            show(Changing { _ in NavigationSplitView { sidebar } detail: { detail } })
            XCTAssertEqual(try bar(), ["item: none"])
            set(1)
            XCTAssertEqual(try bar(), ["item: none"])
            tearDown()
        }
        show(NavigationSplitView { Self.stack("side") } detail: { Text("detail") })
        XCTAssertEqual(try bar(), ["open", "side", "side item: none"])
    }

    /// With a stack in the sidebar too, the window shows the detail's.
    func testStacksInBothColumns() throws {
        show(NavigationSplitView {
            Changing { n in Self.stack("side \(n)") }
        } detail: { Self.stack("detail") })
        let detail = ["detail", "detail item: none", "open"]
        XCTAssertEqual(try bar(), detail)
        set(1)
        XCTAssertNotNil(label("side 1 text"))
        XCTAssertEqual(try bar(), detail, "the sidebar rebuilt itself")
    }

    /// The detail rebuilds itself, with another title.
    func testADetailThatRebuildsItself() throws {
        show(NavigationSplitView { Text("sidebar") } detail: { Changing { n in Self.stack("detail \(n)") } })
        XCTAssertEqual(try bar(), ["detail 0", "detail 0 item: none", "open"])
        set(1)
        XCTAssertEqual(try bar(), ["detail 1", "detail 1 item: none", "open"])
    }

    /// Its structure changes, so it rebuilds itself and isn't updated in place.
    private static let changingSidebar = Changing { n in
        if n == 0 { Text("side 0") } else { VStack { Text("side \(n)") } }
    }

    /// A split view in a stack: the stack's bar stays when a column rebuilds itself.
    func testASplitViewInAStack() throws {
        let split = NavigationSplitView { Self.changingSidebar } detail: {
            Text("detail").toolbar { ToolbarItem { Shown(name: "item") } }
        }
        show(NavigationStack { split.navigationTitle("root") })
        let root = try bar()
        XCTAssertTrue(root.contains("root"), "\(root)")
        set(1)
        XCTAssertNotNil(label("side 1"))
        XCTAssertEqual(try bar(), root)
        tearDown()

        show(NavigationStack { NavigationLink("open") { split.navigationTitle("page") }.navigationTitle("root") })
        click("open")
        let page = try bar()
        XCTAssertTrue(page.contains("page") && page.contains("Back"), "\(page)")
        set(1)
        XCTAssertNotNil(label("side 1"))
        XCTAssertEqual(try bar(), page)
    }

    /// A column that rebuilds itself in a tab that isn't shown.
    func testASplitViewInAHiddenTab() throws {
        show(TabView {
            Tab("one") { Self.stack("first") }
            Tab("two") { NavigationSplitView { Self.changingSidebar } detail: { Self.stack("second") } }
        })
        let first = try bar()
        XCTAssertTrue(first.contains("first"), "\(first)")
        set(1)
        XCTAssertNotNil(label("side 1"))
        XCTAssertEqual(try bar(), first)
    }

    func testNestedSplitViews() throws {
        let item = ToolbarItem { Shown(name: "item") }
        for (name, detail, expected) in [
            ("no stack", AnyView(Text("detail").toolbar { item }), ["item: none"]),
            ("stack", AnyView(Self.stack()), ["open", "root", "root item: none"])] {
            show(Changing { _ in
                NavigationSplitView { Text("outer") } detail: {
                    NavigationSplitView { Text("inner") } detail: { detail }
                }
            })
            XCTAssertEqual(try bar(), expected, name)
            set(1)
            XCTAssertEqual(try bar(), expected, "\(name), rebuilt")
            tearDown()
        }
        show(NavigationSplitView { Text("outer") } detail: {
            NavigationSplitView { Text("inner") } detail: { Text("detail").toolbar { item } }
                .toolbar { ToolbarItem { Shown(name: "around") } }
        })
        XCTAssertEqual(try bar(), ["around: none", "item: none"])
    }

    /// Items around the stack are beside the stack's own.
    func testItemsAroundTheStack() throws {
        for (name, view) in Self.splitViews(Self.stack().toolbar { ToolbarItem { Shown(name: "outer") } }).dropLast() {
            show(Changing { _ in view })
            for n in 1...2 {
                XCTAssertEqual(try bar(), ["open", "outer: none", "root", "root item: none"], name)
                set(n)
            }
            tearDown()
        }
    }

    // MARK: - Freeing the items

    func testARebuildFreesTheItems() throws {
        for (name, view) in Self.splitViews(Self.stack()) {
            show(Changing { _ in view })
            let old = try [track("open"), track("root item: none")]
            set(1)
            XCTAssertEqual(old.map(\.isAlive), [false, false], name)
            tearDown()
        }
    }

    /// Outside a host the stack keeps its pages: a page's items stay while it
    /// is in the stack, and go with it.
    func testAPagesItems() throws {
        show(Self.stack())
        let root = try track("open")
        click("open")
        let page = try track("page item: none")
        XCTAssertTrue(root.isAlive)
        click("Back")
        XCTAssertFalse(page.isAlive)
        XCTAssertTrue(root.isAlive)
        click("open")
        let again = try track("page item: none")
        tearDown()
        XCTAssertEqual([root.isAlive, again.isAlive], [false, false])
    }

    /// An item that closes its own page goes while it is clicked.
    func testAnItemThatClosesItsPage() throws {
        for hosted in [false, true] {
            let stack = NavigationStack {
                Text("root text").navigationTitle("root").toolbar { ToolbarItem { NavigationLink("open") {
                    Text("page text").navigationTitle("page").toolbar { ToolbarItem { Closes() } }
                } } }
            }
            show(hosted ? AnyView(Changing { _ in stack }) : AnyView(stack))
            for _ in 0..<2 {
                click("open")
                let item = try track("close")
                click("close")
                XCTAssertFalse(item.isAlive)
                XCTAssertEqual(try bar(), ["open", "root"])
            }
            tearDown()
        }
    }

    /// The bar of a stack that isn't shown in the title bar goes too.
    func testAnUnusedBar() throws {
        show(NavigationSplitView { Self.stack("side") } detail: { Self.stack("detail") })
        let stack = try XCTUnwrap(all("GtkStack").first { find("side text", in: $0) != nil })
        let object = UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self)
        let data = try XCTUnwrap(g_object_get_data(object, "gtk-swift-window-titlebar"))
        let bar = Tracked(data.assumingMemoryBound(to: GtkWidget.self))
        tearDown()
        XCTAssertFalse(bar.isAlive)
    }

    // MARK: - Helpers

    private func show(_ view: some View, width: Int32 = 800, settle: Double = 0.4) {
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

    /// The texts in the window's title bar, but for its own buttons.
    private func bar() throws -> [String] {
        let bar = try XCTUnwrap(gtk_window_get_titlebar(try XCTUnwrap(windows.last)), "no title bar")
        return all("GtkLabel", in: bar).filter { gtk_widget_get_mapped($0) != 0 }
            .map { String(cString: gtk_label_get_text(OpaquePointer($0))) }.filter { !$0.isEmpty }.sorted()
    }

    private func find(_ text: String, in root: Widget) -> Widget? {
        all("GtkLabel", in: root).first { String(cString: gtk_label_get_text(OpaquePointer($0))) == text }
    }

    private func track(_ text: String) throws -> Tracked { Tracked(try XCTUnwrap(label(text), "no \(text)")) }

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

/// Whether a widget still exists.
private final class Tracked {
    private final class Box { var isAlive = true }
    private let box = Box()
    var isAlive: Bool { box.isAlive }

    init(_ widget: UnsafeMutablePointer<GtkWidget>) {
        g_object_weak_ref(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self), { data, _ in
            Unmanaged<Box>.fromOpaque(data!).takeRetainedValue().isAlive = false
        }, Unmanaged.passRetained(box).toOpaque())
    }
}

private struct Closes: View {
    @Environment(\.navigate) private var navigate
    var body: some View { Button("close") { navigate.pop() } }
}

nonisolated(unsafe) private var builds = 0

private struct Counted: View {
    var body: some View {
        let _ = builds += 1
        Text("counted")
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
