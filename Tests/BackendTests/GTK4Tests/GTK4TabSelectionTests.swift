import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #223: a parent rebuild recreates a TabView, and the new one showed its
/// first tab (or initialTab). It now shows the tab the user picked while its
/// identity stays; initialTab applies on first show and to a new identity.
/// Every parent change here is structural (it adds a row above the
/// TabView). Real mapped window.
final class GTK4TabSelectionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testFirstTabShownWithoutInitialTab() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: nil))
        defer { close(window) }
        XCTAssertEqual(try shownTab(root), "one")
    }

    func testInitialTabHonoredOnFirstShow() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: 1))
        defer { close(window) }
        XCTAssertEqual(try shownTab(root), "two")
    }

    func testOutOfRangeInitialTabShowsFirstTab() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: 7))
        defer { close(window) }
        XCTAssertEqual(try shownTab(root), "one")
    }

    func testPickedTabKeptAcrossParentRebuild() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: nil))
        defer { close(window) }
        try pick("three", in: root)
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 1"), "no structural rebuild")
        XCTAssertEqual(try shownTab(root), "three")
        // And again: the kept tab isn't lost by a second rebuild.
        probe.parent.wrappedValue = 2
        spin()
        XCTAssertEqual(try shownTab(root), "three")
    }

    func testPickedTabWinsOverInitialTabAfterRebuild() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: 1))
        defer { close(window) }
        try pick("one", in: root)
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertEqual(try shownTab(root), "one")
    }

    func testNewIdentityStartsAtInitialTab() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: 1))
        defer { close(window) }
        try pick("three", in: root)
        probe.identity.wrappedValue = 1
        spin()
        XCTAssertEqual(try shownTab(root), "two")
    }

    func testOutOfRangeKeptTabFallsBackToInitialTab() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: 1))
        defer { close(window) }
        try pick("three", in: root)
        probe.tabCount.wrappedValue = 2
        spin()
        XCTAssertEqual(try shownTab(root), "two")
    }

    func testOutOfRangeKeptTabFallsBackToFirstTab() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: nil))
        defer { close(window) }
        try pick("three", in: root)
        probe.tabCount.wrappedValue = 2
        spin()
        XCTAssertEqual(try shownTab(root), "one")
    }

    /// With #216: the kept tab comes back at its own scroll offset.
    func testKeptTabComesBackAtItsScrollOffset() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: nil))
        defer { close(window) }
        try pick("three", in: root)
        let target = try scroll(root, to: 1500)
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertEqual(try shownTab(root), "three")
        let after = try shownOffset(root)
        print("TABSEL kept tab offset: before=\(target) after=\(after)")
        XCTAssertEqual(after, target, accuracy: 0.01)
    }

    /// A tab scrolled, then left, comes back at its offset when picked again
    /// after a rebuild.
    func testHiddenTabKeepsItsScrollOffsetAcrossRebuild() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe, initialTab: nil))
        defer { close(window) }
        try pick("three", in: root)
        let target = try scroll(root, to: 1500)
        try pick("one", in: root)
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertEqual(try shownTab(root), "one")
        try pick("three", in: root)
        let after = try shownOffset(root)
        print("TABSEL hidden tab offset: before=\(target) after=\(after)")
        XCTAssertEqual(after, target, accuracy: 0.01)
    }
}

// MARK: - Fixtures

private final class Probe {
    var parent: Binding<Int>!
    var identity: Binding<Int>!
    var tabCount: Binding<Int>!
}

private struct Tabs: View {
    let probe: Probe
    let initialTab: Int?
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var identity = 0
    @SwiftOpenUI.State var tabCount = 3
    var body: some View {
        if probe.parent == nil {
            probe.parent = $count
            probe.identity = $identity
            probe.tabCount = $tabCount
        }
        let three = tabCount > 2
        return VStack {
            ForEach(0..<count, id: \.self) { Text("rebuild \($0 + 1)") }
            TabView(initialTab: initialTab) {
                Tab("One") { Text("page one") }
                Tab("Two") { Text("page two") }
                if three {
                    Tab("Three") {
                        ScrollView {
                            VStack { ForEach(0..<200, id: \.self) { Text("line \($0)").frame(height: 30) } }
                        }
                    }
                }
            }
            .id(identity)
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

private func spin() {
    let end = Date().addingTimeInterval(0.3)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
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

private func stack(_ root: Widget) throws -> Widget {
    var found: Widget?
    walk(root) { w in
        if found == nil, typeName(w) == "GtkStack" { found = w }
    }
    return try XCTUnwrap(found, "no GtkStack")
}

/// The name of the tab the stack shows.
private func shownTab(_ root: Widget) throws -> String? {
    gtk_stack_get_visible_child_name(OpaquePointer(try stack(root))).map { String(cString: $0) }
}

/// Switch tabs as the stack switcher does.
private func pick(_ name: String, in root: Widget) throws {
    gtk_swift_stack_set_visible_child_name(try stack(root), name)
    spin()
}

/// The vertical adjustment of the scrolled window in the shown tab.
private func shownAdjustment(_ root: Widget) throws -> UnsafeMutablePointer<GtkAdjustment> {
    let page = try XCTUnwrap(gtk_stack_get_visible_child(OpaquePointer(try stack(root))))
    var scrolled: Widget?
    walk(page) { w in
        if scrolled == nil, typeName(w) == "GtkScrolledWindow" { scrolled = w }
    }
    return try XCTUnwrap(gtk_scrolled_window_get_vadjustment(OpaquePointer(try XCTUnwrap(scrolled, "no scrolled window"))))
}

private func shownOffset(_ root: Widget) throws -> Double {
    gtk_adjustment_get_value(try shownAdjustment(root))
}

private func scroll(_ root: Widget, to value: Double) throws -> Double {
    let adj = try shownAdjustment(root)
    gtk_adjustment_set_value(adj, value)
    spin()
    let reached = gtk_adjustment_get_value(adj)
    XCTAssertGreaterThan(reached, 100, "didn't scroll")
    return reached
}

/// The text of every mapped label.
private func shownTexts(in root: Widget) -> [String] {
    var texts: [String] = []
    walk(root) { w in
        if gtk_widget_get_mapped(w) != 0, gtk_swift_is_label(w) != 0,
           let text = gtk_label_get_text(OpaquePointer(w)) {
            texts.append(String(cString: text))
        }
    }
    return texts
}
