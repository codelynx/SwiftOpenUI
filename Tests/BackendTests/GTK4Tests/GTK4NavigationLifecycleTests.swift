import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #181: with a bound path, a NavigationLink click fired the page's
/// onAppear, then onDisappear, then onAppear again: the click built the
/// page, then the path write rebuilt the host, which recreated the stack
/// and replayed the page. Real mapped window, main loop pumped.
final class GTK4NavigationLifecycleTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testClickWithBoundPathAppearsOnce() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        try click("go", in: root)
        print("NAVLOG click with bound path: \(log.lines) pathCount=\(log.path.wrappedValue.count)")
        XCTAssertEqual(log.lines, ["appear 1"])
        XCTAssertEqual(log.path.wrappedValue.count, 1)
        XCTAssertEqual(try XCTUnwrap(liveNavigation(in: root)).entries.count, 2)
    }

    /// Two pages of one type are two views: each appears, and popping the
    /// top one disappears only it.
    func testStackedPagesAreDistinct() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        try click("go", in: root)
        try click("next", in: root)
        XCTAssertEqual(log.lines, ["appear 1", "appear 2"])
        log.lines = []
        var path = log.path.wrappedValue
        path.removeLast()
        log.path.wrappedValue = path
        spin()
        XCTAssertEqual(log.lines, ["disappear 2"])
    }

    /// Back (the stack's pop) removes the page from the path; it disappears
    /// once and the stack shows one page fewer.
    func testBackWithBoundPathDisappearsOnce() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        try click("go", in: root)
        log.lines = []
        XCTAssertEqual(try XCTUnwrap(liveNavigation(in: root)).entries.count, 2)
        try click("Back", in: root)
        XCTAssertEqual(log.lines, ["disappear 1"])
        XCTAssertTrue(log.path.wrappedValue.isEmpty)
        XCTAssertEqual(try XCTUnwrap(liveNavigation(in: root)).entries.count, 1)
    }

    func testPopToRootEmptiesThePath() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        try click("go", in: root)
        try click("next", in: root)
        log.lines = []
        let nav = try XCTUnwrap(liveNavigation(in: root))
        XCTAssertEqual(nav.entries.count, 3)
        nav.popToRoot()
        spin()
        XCTAssertEqual(log.lines, ["disappear 1", "disappear 2"])
        XCTAssertTrue(log.path.wrappedValue.isEmpty)
        XCTAssertEqual(try XCTUnwrap(liveNavigation(in: root)).entries.count, 1)
    }

    func testPathChangesInCodeFireOnce() throws {
        let log = Log()
        let (window, _) = try presented(Bound(log: log))
        defer { close(window) }
        var path = NavigationPath(); path.append(5)
        log.path.wrappedValue = path
        spin()
        XCTAssertEqual(log.lines, ["appear 5"])
        log.lines = []
        log.path.wrappedValue = NavigationPath()
        spin()
        XCTAssertEqual(log.lines, ["disappear 5"])
    }

    /// A path that isn't host state rebuilds nothing: the click pushes the
    /// page directly, once, and the path gets the value once.
    func testClickWithUnhostedPathPushesDirectly() throws {
        let log = Log()
        let store = PathStore()
        let (window, root) = try presented(Unhosted(log: log, store: store))
        defer { close(window) }
        try click("go", in: root)
        XCTAssertEqual(log.lines, ["appear 1"])
        XCTAssertEqual(store.path.count, 1)
        let nav = try XCTUnwrap(liveNavigation(in: root))
        XCTAssertEqual(nav.entries.count, 2)
        log.lines = []
        // Nothing installs this stack's header bar in the test window (an
        // app's window does), so pop through the context, as Back does.
        nav.pop()
        spin()
        XCTAssertEqual(log.lines, ["disappear 1"])
        XCTAssertTrue(store.path.isEmpty)
        XCTAssertEqual(nav.entries.count, 1)
    }
}

// MARK: - Fixtures

private final class Log { var lines: [String] = []; var path: Binding<NavigationPath>! }

private func page(_ n: Int, log: Log) -> some View {
    VStack {
        NavigationLink("next", value: n + 1)
        Text("page \(n)")
            .onAppear { log.lines.append("appear \(n)") }
            .onDisappear { log.lines.append("disappear \(n)") }
    }
}

private struct Bound: View {
    let log: Log
    @SwiftOpenUI.State var path = NavigationPath()
    var body: some View {
        if log.path == nil { log.path = $path }
        return NavigationStack(path: $path) {
            NavigationLink("go", value: 1)
                .navigationDestination(for: Int.self) { n in page(n, log: log) }
        }
    }
}

private final class PathStore { var path = NavigationPath() }

/// The path lives outside any host's state.
private struct Unhosted: View {
    let log: Log
    let store: PathStore
    var body: some View {
        NavigationStack(path: Binding(get: { store.path }, set: { store.path = $0 })) {
            NavigationLink("go", value: 1)
                .navigationDestination(for: Int.self) { n in page(n, log: log) }
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func presented<V: View>(_ view: V) throws -> (Widget, Widget) {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        gtk_window_destroy(windowPointer(window))
        throw XCTSkip("window never allocated (no compositor?)")
    }
    spin()
    return (window, content)
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    spin()
}

/// Long enough for the 200 ms slide and the deferred page removal.
private func spin() {
    let end = Date().addingTimeInterval(0.4)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        usleep(2_000)
    }
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

/// The mapped button labeled `title`, anywhere in the window (the Back
/// button lives in the header bar, outside the content).
private func button(_ title: String, in root: Widget) -> Widget? {
    guard let top = gtk_widget_get_root(root).map({ UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWidget.self) }) else { return nil }
    var found: Widget?
    walk(top) { w in
        guard found == nil, typeName(w) == "GtkButton", gtk_widget_get_mapped(w) != 0 else { return }
        var child = gtk_widget_get_first_child(w)
        while let c = child {
            if gtk_swift_is_label(c) != 0, let t = gtk_label_get_text(OpaquePointer(c)), String(cString: t) == title {
                found = w
            }
            child = gtk_widget_get_next_sibling(c)
        }
    }
    return found
}

private func click(_ title: String, in root: Widget) throws {
    let target = try XCTUnwrap(button(title, in: root), "no mapped \(title) button")
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(target))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
    spin()
}

/// The live stack's context: the GtkStack that carries one.
private func liveNavigation(in root: Widget) -> GTKNavigationContext? {
    var found: GTKNavigationContext?
    walk(root) { w in
        guard found == nil, typeName(w) == "GtkStack" else { return }
        let gobject = UnsafeMutableRawPointer(w).assumingMemoryBound(to: GObject.self)
        if let raw = g_object_get_data(gobject, "nav-context") {
            found = Unmanaged<GTKNavigationContext>.fromOpaque(raw).takeUnretainedValue()
        }
    }
    return found
}
