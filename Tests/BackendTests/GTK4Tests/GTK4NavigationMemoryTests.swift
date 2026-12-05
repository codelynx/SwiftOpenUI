import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #193: a page pushed by a closure NavigationLink, or by value with no
/// bound path, lived only in the GtkStack, so a rebuild of the host that
/// recreates the stack dropped it. The stack now remembers those pages in
/// its host's RestorableStateStore and replays them. Mirrors
/// Win32NavigationMemoryTests (#207). Every parent change is structural (it
/// adds a row), so the narrow update path can't keep the stack by accident.
/// Real mapped window, main loop pumped.
final class GTK4NavigationMemoryTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    /// On develop the page disappeared with the rebuild.
    func testClosurePageSurvivesParentRebuild() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        try click("open", in: root)
        XCTAssertTrue(shownTexts(in: root).contains("detail 1: 0"), "\(shownTexts(in: root))")
        log.count.wrappedValue = 1
        spin()
        log.count.wrappedValue = 2
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("row 1"), "no structural rebuild")
        XCTAssertTrue(shownTexts(in: root).contains("detail 1: 0"), "page lost: \(shownTexts(in: root))")
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 2)
        // Built inside the rebuild, it appeared once, and rebuilds don't
        // make it appear again.
        XCTAssertEqual(log.lines, ["appear 1"])
    }

    /// The page's own @State survives the rebuild too.
    func testClosurePageKeepsItsState() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        try click("open", in: root)
        try XCTUnwrap(log.pageCounts[1]).wrappedValue = 5
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("detail 1: 5"), "\(shownTexts(in: root))")
        log.count.wrappedValue = 1
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("detail 1: 5"), "\(shownTexts(in: root))")
    }

    /// Back removes it for good: a later rebuild doesn't bring it back.
    func testBackForgetsThePage() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        try click("open", in: root)
        try XCTUnwrap(liveNavigation(in: root)).pop()
        spin()
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        XCTAssertEqual(log.lines, ["appear 1", "disappear 1"])
        log.count.wrappedValue = 1
        spin()
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        XCTAssertFalse(shownTexts(in: root).contains { $0.hasPrefix("detail") }, "\(shownTexts(in: root))")
    }

    /// Back from the second of two remembered pages leaves the first.
    func testBackFromTheSecondPageKeepsTheFirst() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        try click("open", in: root)
        try click("deeper", in: root)
        XCTAssertTrue(shownTexts(in: root).contains("detail 2: 0"), "\(shownTexts(in: root))")
        try XCTUnwrap(liveNavigation(in: root)).pop()
        spin()
        log.count.wrappedValue = 1
        spin()
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 2)
        XCTAssertTrue(shownTexts(in: root).contains("detail 1: 0"), "\(shownTexts(in: root))")
    }

    /// Pop-to-root from two levels deep forgets both pages. The second page
    /// was pushed from a page the rebuild had already recreated, so this
    /// also checks that a remembered page's builder uses the new stack.
    func testPopToRootFromTwoLevelsDeepForgetsThePages() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        try click("open", in: root)
        try click("deeper", in: root)
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 3)
        // Pop-to-root through the page's environment, as a page would.
        try XCTUnwrap(log.navigate[2]).popToRoot()
        spin()
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        XCTAssertEqual(log.lines.sorted(), ["appear 1", "appear 2", "disappear 1", "disappear 2"],
                       "\(log.lines)")
        log.count.wrappedValue = 1
        spin()
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        XCTAssertFalse(shownTexts(in: root).contains { $0.hasPrefix("detail") }, "\(shownTexts(in: root))")
    }

    /// A value pushed with no bound path is kept the same way.
    func testUnboundValuePageSurvivesParentRebuild() throws {
        let log = Log()
        let (window, root) = try presented(Unbound(log: log))
        defer { close(window) }
        try click("go", in: root)
        XCTAssertTrue(shownTexts(in: root).contains("value page 7"), "\(shownTexts(in: root))")
        log.count.wrappedValue = 1
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("row 0"), "no structural rebuild")
        XCTAssertTrue(shownTexts(in: root).contains("value page 7"), "page lost: \(shownTexts(in: root))")
        try XCTUnwrap(liveNavigation(in: root)).pop()
        spin()
        log.count.wrappedValue = 2
        spin()
        XCTAssertFalse(shownTexts(in: root).contains("value page 7"), "\(shownTexts(in: root))")
    }

    /// With no host around the stack there is nothing to remember in: the
    /// link pushes the page here, as before.
    func testUnhostedClosureLinkStillPushes() throws {
        let log = Log()
        let (window, root) = try presented(
            NavigationStack {
                NavigationLink("open") { Detail(level: 1, log: log) }
            }
        )
        defer { close(window) }
        try click("open", in: root)
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 2)
        XCTAssertTrue(shownTexts(in: root).contains("detail 1: 0"), "\(shownTexts(in: root))")
    }
}

/// #193 + #184: a remembered page's push and Back go through a rebuild that
/// recreates the stack; the new stack still slides.
final class GTK4NavigationMemoryAnimationTests: XCTestCase {
    private static var animationsWere: Bool?

    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
        // Test processes run with gtk-enable-animations off.
        animationsWere = setAnimationsEnabled(true)
    }

    override class func tearDown() {
        if let animationsWere { _ = setAnimationsEnabled(animationsWere) }
        super.tearDown()
    }

    func testPushOfARememberedPageSlidesLeft() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        let samples = try clickAndWatch("open", in: root)
        XCTAssertEqual(samples.first?.page, "root", "\(samples)")
        XCTAssertTrue(samples.contains { $0.page == "detail 1" && $0.transition == "slide-left" && $0.running },
                      "no slide-left to the page: \(samples)")
        XCTAssertEqual(samples.last?.page, "detail 1")
    }

    func testBackFromARememberedPageSlidesRight() throws {
        let log = Log()
        let (window, root) = try presented(Closure(log: log))
        defer { close(window) }
        _ = try clickAndWatch("open", in: root)
        try XCTUnwrap(liveNavigation(in: root)).pop()
        let samples = watch(root)
        XCTAssertEqual(samples.first?.page, "picture", "didn't start on the popped page's image: \(samples)")
        XCTAssertTrue(samples.contains { $0.page == "root" && $0.transition == "slide-right" && $0.running },
                      "no slide-right to the root page: \(samples)")
        XCTAssertEqual(samples.last?.page, "root")
        XCTAssertFalse(stackHasPicture(root), "the image page outlived the transition")
    }
}

// MARK: - Fixtures

/// True while a body is evaluated for a real render (inside a pass). GTK
/// also evaluates bodies to describe them, on copies.
private var rendering: Bool {
    GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true
}

private final class Log {
    var lines: [String] = []
    var count: Binding<Int>!
    /// Each detail page's @State, by level.
    var pageCounts: [Int: Binding<Int>] = [:]
    /// Each detail page's navigate action, by level.
    var navigate: [Int: NavigateAction] = [:]
}

private struct Detail: View {
    let level: Int
    let log: Log
    @SwiftOpenUI.State var n = 0
    @SwiftOpenUI.Environment(\.navigate) var navigate

    var body: some View {
        if rendering {
            log.pageCounts[level] = $n
            log.navigate[level] = navigate
        }
        return VStack {
            Text("detail \(level): \(n)")
                .onAppear { log.lines.append("appear \(level)") }
                .onDisappear { log.lines.append("disappear \(level)") }
            NavigationLink("deeper") { Detail(level: level + 1, log: log) }
        }
    }
}

private struct Closure: View {
    let log: Log
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if log.count == nil { log.count = $count }
        return VStack {
            // A structural change on every count.
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            NavigationStack {
                NavigationLink("open") { Detail(level: 1, log: log) }
                    .navigationTitle("Home")
            }
        }
    }
}

private struct Unbound: View {
    let log: Log
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if log.count == nil { log.count = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            NavigationStack {
                NavigationLink("go", value: 7)
                    .navigationDestination(for: Int.self) { n in Text("value page \(n)") }
            }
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
        if text.hasPrefix("detail ") { name = String(text.prefix { $0 != ":" }) }
        if text == "open" { name = "root" }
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

private func emitClicked(_ title: String, in root: Widget) throws {
    let target = try XCTUnwrap(button(title, in: root), "no mapped \(title) button")
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(target))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}

private func clickAndWatch(_ title: String, in root: Widget) throws -> [Sample] {
    try emitClicked(title, in: root)
    return watch(root)
}

private func click(_ title: String, in root: Widget) throws {
    try emitClicked(title, in: root)
    spin()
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
    gtk_window_set_default_size(windowPointer(window), 400, 400)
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

private func labelText(_ widget: Widget) -> String? {
    guard gtk_swift_is_label(widget) != 0, let t = gtk_label_get_text(OpaquePointer(widget)) else { return nil }
    return String(cString: t)
}

/// The text of every mapped label: a page the stack doesn't show isn't
/// mapped.
private func shownTexts(in root: Widget) -> [String] {
    var texts: [String] = []
    walk(root) { w in
        if gtk_widget_get_mapped(w) != 0, let text = labelText(w) { texts.append(text) }
    }
    return texts
}

/// The mapped button labeled `title`, anywhere in the window.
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
