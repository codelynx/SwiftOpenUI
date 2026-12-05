import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Issue #173 on GTK4: `.onAppear` / `.onDisappear` by view identity.
///
/// Before the fix, GTK4 skipped `onAppear` for any view built while its
/// host was already on screen, so it never re-fired on a rebuild, but a
/// view first shown in a later rebuild never fired at all (probe B). Each
/// probe prints a `PROBE` line. Everything runs in a real mapped window,
/// pumping the main loop, as in an app.
///
/// Which update path ran is read from widget identity: the narrow path
/// mutates widgets in place, a full rebuild replaces every widget under the
/// host. A held label still in the window means the narrow path ran.
final class GTK4OnAppearRebuildTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        AppearProbe.reset()
    }

    // MARK: - Probes A–C (from probe/gtk4-onappear-expansion, 49d5715)

    /// A: the counter also changes the row count, forcing a full rebuild.
    func testA_RebuildDoesNotRefireOnAppear() throws {
        let (window, root) = try presented(RebuildCounter())
        defer { close(window) }
        let initial = AppearProbe.appeared
        let held = try heldLabel(root, text: "count 0")
        defer { g_object_unref(gpointer(held)) }
        setCount(1)
        setCount(2)
        let path = inWindow(held) ? "narrow" : "full-rebuild"
        print("PROBE A rebuild-refire: initial=\(initial) after2Rebuilds=\(AppearProbe.appeared) expected=1 path=\(path)")
        XCTAssertEqual(initial, 1, "onAppear should fire once when first shown")
        XCTAssertEqual(AppearProbe.appeared, 1, "onAppear fired again on a rebuild")
    }

    /// B: a view first shown in a later rebuild, while its host is on
    /// screen. Failed on develop before the fix (0).
    func testB_LateAppearanceFiresOnAppear() throws {
        let (window, root) = try presented(LateAppearance())
        defer { close(window) }
        let before = AppearProbe.appeared
        let held = try heldLabel(root, text: "show false")
        defer { g_object_unref(gpointer(held)) }
        AppearProbe.showBinding?.wrappedValue = true
        spin()
        let shown = labelTexts(in: root).contains("x")
        let path = inWindow(held) ? "narrow" : "full-rebuild"
        print("PROBE B late-appearance: beforeShow=\(before) afterShow=\(AppearProbe.appeared) xShown=\(shown) expected=1 path=\(path)")
        XCTAssertTrue(shown, "the late view isn't on screen")
        XCTAssertEqual(before, 0)
        XCTAssertEqual(AppearProbe.appeared, 1, "a view that appeared in a rebuild never got onAppear")
    }

    /// C: only the text changes.
    func testC_TextOnlyChangeDoesNotRefireOnAppear() throws {
        let (window, root) = try presented(TextOnlyCounter())
        defer { close(window) }
        let initial = AppearProbe.appeared
        let held = try heldLabel(root, text: "count 0")
        defer { g_object_unref(gpointer(held)) }
        setCount(1)
        setCount(2)
        let path = inWindow(held) ? "narrow" : "full-rebuild"
        let text = labelTexts(in: root).first ?? "<none>"
        print("PROBE C text-only: initial=\(initial) after2Changes=\(AppearProbe.appeared) shown=\"\(text)\" expected=1 path=\(path)")
        XCTAssertEqual(text, "count 2")
        XCTAssertEqual(initial, 1)
        XCTAssertEqual(AppearProbe.appeared, 1)
    }

    /// C-control, report only: which path a text-only change takes without
    /// `.onAppear`, to compare with C. Asserts nothing about the path.
    func testC_ControlReportsUpdatePath() throws {
        let (window, root) = try presented(PlainTextCounter())
        defer { close(window) }
        let held = try heldLabel(root, text: "count 0")
        defer { g_object_unref(gpointer(held)) }
        setCount(1)
        setCount(2)
        let path = inWindow(held) ? "narrow" : "full-rebuild"
        print("PROBE C-control text-only, no onAppear: shown=\"\(labelTexts(in: root).first ?? "<none>")\" path=\(path)")
        XCTAssertEqual(labelTexts(in: root).first, "count 2")
    }

    // MARK: - The cases from Win32OnAppearRebuildTests (#179)

    /// A view shown later appears once and disappears when hidden. The view
    /// beside it neither disappears nor reappears.
    func testLateViewAppearsAndDisappears() throws {
        let probe = LogProbe()
        let (window, _) = try presented(LateView(probe: probe))
        defer { close(window) }
        XCTAssertEqual(probe.log, ["appear fixed"])
        probe.log = []

        probe.show.wrappedValue = true
        spin()
        XCTAssertEqual(probe.log, ["appear late"])
        probe.log = []

        probe.count.wrappedValue = 1
        spin()
        XCTAssertEqual(probe.log, [], "an unrelated rebuild fired lifecycle actions")

        probe.show.wrappedValue = false
        spin()
        XCTAssertEqual(probe.log, ["disappear late"])
    }

    /// A parent rebuild recreates the stateful child's host; the child's
    /// views must not disappear and reappear. Hiding and showing it again
    /// does fire.
    func testParentRebuildDoesNotRefireChild() throws {
        let probe = LogProbe()
        let (window, _) = try presented(Parent(probe: probe))
        defer { close(window) }
        XCTAssertEqual(probe.log, ["appear child"])
        probe.log = []

        probe.count.wrappedValue = 1
        spin()
        probe.count.wrappedValue = 2
        spin()
        XCTAssertEqual(probe.log, [], "a parent rebuild re-fired the child's lifecycle")

        probe.show.wrappedValue = false
        spin()
        XCTAssertEqual(probe.log, ["disappear child"])
        probe.log = []

        probe.show.wrappedValue = true
        spin()
        XCTAssertEqual(probe.log, ["appear child"])
    }

    /// Destroying the window that holds the host disappears its views.
    func testDestroyingTheHostDisappears() throws {
        let probe = LogProbe()
        let (window, _) = try presented(LateView(probe: probe))
        probe.log = []
        close(window)
        XCTAssertEqual(probe.log, ["disappear fixed"])
    }

    /// A view rendered into a page that isn't on screen yet waits for it:
    /// onAppear runs when the page is first shown, as it did before.
    func testAppearWaitsUntilTheViewIsShown() throws {
        let probe = LogProbe()
        let (window, root) = try presented(TwoTabs(probe: probe))
        defer { close(window) }
        XCTAssertEqual(probe.log, ["appear first"])
        probe.log = []

        let stack = try XCTUnwrap(findWidget(named: "GtkStack", in: root))
        let second = try XCTUnwrap(gtk_widget_get_last_child(stack))
        gtk_stack_set_visible_child(OpaquePointer(stack), second)
        spin()
        XCTAssertEqual(probe.log, ["appear second"])
    }
}

// MARK: - Fixtures

private enum AppearProbe {
    nonisolated(unsafe) static var appeared = 0
    nonisolated(unsafe) static var countBinding: Binding<Int>?
    nonisolated(unsafe) static var showBinding: Binding<Bool>?
    static func reset() { appeared = 0; countBinding = nil; showBinding = nil }
    /// Keeps the first binding: later describe passes may be on copies.
    static func capture(_ b: Binding<Int>) { if countBinding == nil { countBinding = b } }
    static func capture(_ b: Binding<Bool>) { if showBinding == nil { showBinding = b } }
}

private struct RebuildCounter: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        AppearProbe.capture($n)
        return VStack {
            Text("count \(n)").onAppear { AppearProbe.appeared += 1 }
            ForEach(0..<n, id: \.self) { i in Text("row \(i)") }
        }
    }
}

private struct TextOnlyCounter: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        AppearProbe.capture($n)
        return Text("count \(n)").onAppear { AppearProbe.appeared += 1 }
    }
}

private struct PlainTextCounter: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        AppearProbe.capture($n)
        return Text("count \(n)")
    }
}

private struct LateAppearance: View {
    @SwiftOpenUI.State var show = false
    var body: some View {
        AppearProbe.capture($show)
        return VStack {
            Text("show \(show)")
            if show {
                Text("x").onAppear { AppearProbe.appeared += 1 }
            }
        }
    }
}

private final class LogProbe {
    var count: Binding<Int>!
    var show: Binding<Bool>!
    var log: [String] = []
    func capture(count: Binding<Int>) { if self.count == nil { self.count = count } }
    func capture(show: Binding<Bool>) { if self.show == nil { self.show = show } }
}

/// `late` is shown by an `if` in a later rebuild; `fixed` is always there,
/// below it.
private struct LateView: View {
    let probe: LogProbe
    @SwiftOpenUI.State var show = false
    @SwiftOpenUI.State var count = 0
    var body: some View {
        probe.capture(show: $show)
        probe.capture(count: $count)
        return VStack {
            if show {
                Text("late")
                    .onAppear { probe.log.append("appear late") }
                    .onDisappear { probe.log.append("disappear late") }
            }
            Text("fixed \(count)")
                .onAppear { probe.log.append("appear fixed") }
                .onDisappear { probe.log.append("disappear fixed") }
        }
    }
}

/// A stateful child, recreated by every parent rebuild.
private struct Child: View {
    let probe: LogProbe
    @SwiftOpenUI.State var local = 0
    var body: some View {
        Text("child \(local)")
            .onAppear { probe.log.append("appear child") }
            .onDisappear { probe.log.append("disappear child") }
    }
}

private struct Parent: View {
    let probe: LogProbe
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var show = true
    var body: some View {
        probe.capture(count: $count)
        probe.capture(show: $show)
        return VStack {
            Text("parent \(count)")
            if show { Child(probe: probe) }
        }
    }
}

private struct TwoTabs: View {
    let probe: LogProbe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        probe.capture(count: $count)
        return TabView {
            Tab("First") {
                Text("first \(count)")
                    .onAppear { probe.log.append("appear first") }
            }
            Tab("Second") {
                Text("second")
                    .onAppear { probe.log.append("appear second") }
            }
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func presented<V: View>(_ view: V, height: Int32 = 300) throws -> (Widget, Widget) {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, height)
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

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

private func setCount(_ n: Int) {
    AppearProbe.countBinding?.wrappedValue = n
    spin()
}

/// A label with `text`, held so a full rebuild can't reuse its address.
private func heldLabel(_ root: Widget, text: String) throws -> Widget {
    var found: Widget?
    walk(root) { w in
        if found == nil, gtk_swift_is_label(w) != 0,
           let t = gtk_label_get_text(OpaquePointer(w)), String(cString: t) == text {
            found = w
        }
    }
    let label = try XCTUnwrap(found, "no label \"\(text)\"")
    g_object_ref(gpointer(label))
    return label
}

private func inWindow(_ widget: Widget) -> Bool {
    gtk_widget_get_root(widget) != nil
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func findWidget(named name: String, in widget: Widget) -> Widget? {
    var found: Widget?
    walk(widget) { w in
        if found == nil, String(cString: g_type_name(gtk_swift_get_widget_type(w))) == name { found = w }
    }
    return found
}

private func labelTexts(in widget: Widget) -> [String] {
    var texts: [String] = []
    walk(widget) { w in
        if gtk_swift_is_label(w) != 0, gtk_widget_get_mapped(w) != 0,
           let text = gtk_label_get_text(OpaquePointer(w)) {
            texts.append(String(cString: text))
        }
    }
    return texts
}
