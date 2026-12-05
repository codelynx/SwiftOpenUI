import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #184: with a `@State` path, a NavigationLink click or Back rebuilds the
/// host, which recreates the GtkStack from the path, so GTK never slid. The
/// new stack now shows what the old one showed and slides to its top page
/// once it is on screen. Real mapped window; the live stack is sampled on
/// every main-loop iteration.
final class GTK4NavigationAnimationTests: XCTestCase {
    private static var animationsWere: Bool?

    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
        // Test processes run with gtk-enable-animations off, and GtkStack
        // then switches pages without a transition. Turn it on here.
        animationsWere = setAnimationsEnabled(true)
    }

    override class func tearDown() {
        if let animationsWere { _ = setAnimationsEnabled(animationsWere) }
        super.tearDown()
    }

    func testPushSlidesLeftFromThePreviousPage() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        let samples = try clickAndWatch("go", in: root)
        print("NAVANIM push: \(samples.map(\.description))")
        XCTAssertEqual(samples.first?.page, "root", "the new stack didn't start on the previous page")
        XCTAssertTrue(samples.contains { $0.page == "page 1" && $0.transition == "slide-left" && $0.running },
                      "no slide-left to page 1")
        XCTAssertEqual(samples.last?.page, "page 1")
        XCTAssertEqual(log.lines, ["appear 1"])
    }

    func testBackSlidesRightFromAnImageOfThePoppedPage() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        _ = try clickAndWatch("go", in: root)
        log.lines = []
        let samples = try clickAndWatch("Back", in: root)
        print("NAVANIM back: \(samples.map(\.description))")
        XCTAssertEqual(samples.first?.page, "picture", "the new stack didn't start on the popped page's image")
        XCTAssertTrue(samples.contains { $0.page == "root" && $0.transition == "slide-right" && $0.running },
                      "no slide-right to the root page")
        XCTAssertEqual(samples.last?.page, "root")
        XCTAssertFalse(stackHasPicture(root), "the image page outlived the transition")
        XCTAssertEqual(log.lines, ["disappear 1"])
        XCTAssertTrue(log.path.wrappedValue.isEmpty)
    }

    func testPopToRootSlidesRight() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        _ = try clickAndWatch("go", in: root)
        _ = try clickAndWatch("next", in: root)
        log.lines = []
        let nav = try XCTUnwrap(liveNavigation(in: root))
        nav.popToRoot()
        let samples = watch(root)
        XCTAssertEqual(samples.first?.page, "picture")
        XCTAssertTrue(samples.contains { $0.page == "root" && $0.transition == "slide-right" && $0.running })
        XCTAssertEqual(samples.last?.page, "root")
        XCTAssertFalse(stackHasPicture(root))
        XCTAssertEqual(log.lines, ["disappear 1", "disappear 2"])
    }

    /// A path change made in code animates too, as in SwiftUI.
    func testPathChangeInCodeSlides() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        var path = NavigationPath(); path.append(3)
        log.path.wrappedValue = path
        let samples = watch(root)
        XCTAssertEqual(samples.first?.page, "root")
        XCTAssertTrue(samples.contains { $0.page == "page 3" && $0.running })
        XCTAssertEqual(samples.last?.page, "page 3")
        XCTAssertEqual(log.lines, ["appear 3"])
    }

    /// A rebuild that doesn't change the page count shows the top page at
    /// once, with no transition.
    func testOrdinaryRebuildDoesNotAnimate() throws {
        let log = Log()
        let (window, root) = try presented(Bound(log: log))
        defer { close(window) }
        _ = try clickAndWatch("go", in: root)
        log.lines = []
        log.count.wrappedValue = 1
        let samples = watch(root)
        print("NAVANIM ordinary rebuild: \(samples.map(\.description))")
        XCTAssertTrue(samples.allSatisfy { $0.page == "page 1" && !$0.running }, "\(samples)")
        XCTAssertEqual(log.lines, [])
    }

    /// First render with a non-empty path: the top page, no transition.
    func testInitialRenderWithPathDoesNotAnimate() throws {
        let log = Log()
        var path = NavigationPath(); path.append(7)
        let (window, root) = try presented(Bound(log: log, initialPath: path))
        defer { close(window) }
        let samples = watch(root)
        XCTAssertTrue(samples.allSatisfy { $0.page == "page 7" && !$0.running }, "\(samples)")
    }

    /// A path that isn't host state rebuilds nothing; the click pushes in
    /// place and slides, as before.
    func testUnhostedPathStillSlides() throws {
        let log = Log()
        let store = PathStore()
        let (window, root) = try presented(Unhosted(log: log, store: store))
        defer { close(window) }
        let stackBefore = try XCTUnwrap(liveNavigation(in: root)).stack
        let samples = try clickAndWatch("go", in: root)
        XCTAssertEqual(try XCTUnwrap(liveNavigation(in: root)).stack, stackBefore, "the stack was recreated")
        XCTAssertTrue(samples.contains { $0.page == "page 1" && $0.transition == "slide-left" && $0.running })
        XCTAssertEqual(log.lines, ["appear 1"])
    }
}

// MARK: - Fixtures

private final class Log {
    var lines: [String] = []
    var path: Binding<NavigationPath>!
    var count: Binding<Int>!
}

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
    @SwiftOpenUI.State var path: NavigationPath
    @SwiftOpenUI.State var count = 0

    init(log: Log, initialPath: NavigationPath = NavigationPath()) {
        self.log = log
        self._path = SwiftOpenUI.State(wrappedValue: initialPath)
    }

    var body: some View {
        if log.path == nil { log.path = $path; log.count = $count }
        return NavigationStack(path: $path) {
            VStack {
                NavigationLink("go", value: 1)
                Text("root \(count)")
            }
            .navigationDestination(for: Int.self) { n in page(n, log: log) }
        }
    }
}

private final class PathStore { var path = NavigationPath() }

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

// MARK: - Watching the stack

private struct Sample: Equatable, CustomStringConvertible {
    let page: String
    let transition: String
    let running: Bool
    var description: String { "\(page)/\(transition)\(running ? "/running" : "")" }
}

/// Every distinct state the live stack goes through while the main loop
/// runs for a while (long enough for the 200 ms slide and its cleanup).
private func watch(_ root: Widget, seconds: Double = 0.9) -> [Sample] {
    var samples: [Sample] = []
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        _ = g_main_context_iteration(nil, 0)
        if let sample = currentSample(root), samples.last != sample {
            samples.append(sample)
        }
        usleep(500)
    }
    return samples
}

private func currentSample(_ root: Widget) -> Sample? {
    guard let nav = liveNavigation(in: root),
          let visible = gtk_stack_get_visible_child(nav.stack) else { return nil }
    let transition: String
    switch gtk_stack_get_transition_type(nav.stack) {
    case GTK_STACK_TRANSITION_TYPE_SLIDE_LEFT: transition = "slide-left"
    case GTK_STACK_TRANSITION_TYPE_SLIDE_RIGHT: transition = "slide-right"
    case GTK_STACK_TRANSITION_TYPE_NONE: transition = "none"
    default: transition = "other"
    }
    return Sample(page: pageName(visible), transition: transition,
                  running: gtk_stack_get_transition_running(nav.stack) != 0)
}

private func pageName(_ page: Widget) -> String {
    if typeName(page) == "GtkPicture" { return "picture" }
    var name = "?"
    walk(page) { w in
        guard name == "?", let text = labelText(w) else { return }
        if text.hasPrefix("page ") { name = text }
        if text == "go" { name = "root" }
    }
    return name
}

private func stackHasPicture(_ root: Widget) -> Bool {
    guard let nav = liveNavigation(in: root) else { return false }
    var found = false
    var child = gtk_widget_get_first_child(UnsafeMutableRawPointer(nav.stack).assumingMemoryBound(to: GtkWidget.self))
    while let c = child {
        if typeName(c) == "GtkPicture" { found = true }
        child = gtk_widget_get_next_sibling(c)
    }
    return found
}

private func clickAndWatch(_ title: String, in root: Widget) throws -> [Sample] {
    let target = try XCTUnwrap(button(title, in: root), "no mapped \(title) button")
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(target))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
    return watch(root)
}

// MARK: - Helpers

/// Set gtk-enable-animations; returns the previous value, or nil without GTK.
private func setAnimationsEnabled(_ enabled: Bool) -> Bool? {
    guard gtk_is_initialized() != 0, let settings = gtk_settings_get_default() else { return nil }
    let object = UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self)
    var value = GValue()
    g_value_init(&value, GType(5 << 2)) // G_TYPE_BOOLEAN
    defer { g_value_unset(&value) }
    g_object_get_property(object, "gtk-enable-animations", &value)
    let previous = g_value_get_boolean(&value) != 0
    g_value_set_boolean(&value, enabled ? 1 : 0)
    g_object_set_property(object, "gtk-enable-animations", &value)
    return previous
}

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
    _ = watch(content, seconds: 0.3)
    return (window, content)
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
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

private func labelText(_ widget: Widget) -> String? {
    guard gtk_swift_is_label(widget) != 0, let t = gtk_label_get_text(OpaquePointer(widget)) else { return nil }
    return String(cString: t)
}

/// The mapped button labeled `title`, anywhere in the window (Back is in
/// the header bar, outside the content).
private func button(_ title: String, in root: Widget) -> Widget? {
    guard let top = gtk_widget_get_root(root).map({ UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWidget.self) }) else { return nil }
    var found: Widget?
    walk(top) { w in
        guard found == nil, typeName(w) == "GtkButton", gtk_widget_get_mapped(w) != 0 else { return }
        var child = gtk_widget_get_first_child(w)
        while let c = child {
            if labelText(c) == title { found = w }
            child = gtk_widget_get_next_sibling(c)
        }
    }
    return found
}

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
