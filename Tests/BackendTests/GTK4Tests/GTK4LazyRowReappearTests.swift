import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #198: in a lazy container, a row's views get onDisappear when the row
/// scrolls out (its `.task` is cancelled), and onAppear again when it
/// scrolls back in (its `.task` starts again), as in SwiftUI. Its @State is
/// kept across that (#197). A parent rebuild while the row stays on screen
/// doesn't re-fire anything. Real mapped window, real scrolling.
final class GTK4LazyRowReappearTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testLazyVStackRowReappearsWhenScrolledBack() throws {
        try assertRowReappears(.lazyStack)
    }

    func testVirtualizedListRowReappearsWhenScrolledBack() throws {
        try assertRowReappears(.list)
    }

    func testLazyVGridRowReappearsWhenScrolledBack() throws {
        try assertRowReappears(.grid)
    }

    func testOutlineGroupRowReappearsWhenScrolledBack() throws {
        try assertRowReappears(.tree)
    }

    private func assertRowReappears(_ kind: Kind, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, kind: kind))
        defer { close(window) }
        XCTAssertEqual(probe.counts, Counts(appear: 1, disappear: 0, taskStarts: 1, taskCancels: 0),
                       "\(kind) at first", line: line)
        try XCTUnwrap(probe.state, line: line).wrappedValue = 5
        spin()

        try scroll(root, toEnd: true)
        print("REAPPEAR \(kind) scrolled out: \(probe.counts)")
        XCTAssertFalse(shownTexts(in: root).contains { $0.hasPrefix("watched") }, "row 0 still shown", line: line)
        XCTAssertEqual(probe.counts, Counts(appear: 1, disappear: 1, taskStarts: 1, taskCancels: 1),
                       "\(kind) after scrolling out", line: line)

        try scroll(root, toEnd: false)
        print("REAPPEAR \(kind) scrolled back: \(probe.counts)")
        XCTAssertEqual(probe.counts, Counts(appear: 2, disappear: 1, taskStarts: 2, taskCancels: 1),
                       "\(kind) after scrolling back", line: line)
        XCTAssertTrue(shownTexts(in: root).contains("watched: 5"), "@State lost: \(shownTexts(in: root))", line: line)
    }

    /// A row's content that isn't inside a stateful view (a modifier right
    /// on the row's Text) reappears too.
    func testPlainRowContentReappearsWhenScrolledBack() throws {
        let probe = Probe()
        let (window, root) = try presented(PlainRows(probe: probe))
        defer { close(window) }
        try scroll(root, toEnd: true)
        try scroll(root, toEnd: false)
        print("REAPPEAR plain: \(probe.counts)")
        XCTAssertEqual(probe.counts.appear, 2)
        XCTAssertEqual(probe.counts.disappear, 1)
    }

    /// A row whose widget is unmapped and mapped again without being
    /// rebuilt (the list hidden, then shown) disappears and appears again.
    func testRowReappearsWhenItsWidgetIsShownAgain() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, kind: .lazyStack))
        defer { close(window) }
        try XCTUnwrap(probe.state).wrappedValue = 3
        spin()
        let list = try XCTUnwrap(firstWidget(named: "GtkScrolledWindow", in: root))
        gtk_widget_set_visible(list, 0)
        spin()
        XCTAssertEqual(probe.counts, Counts(appear: 1, disappear: 1, taskStarts: 1, taskCancels: 1))
        gtk_widget_set_visible(list, 1)
        spin()
        XCTAssertEqual(probe.counts, Counts(appear: 2, disappear: 1, taskStarts: 2, taskCancels: 1))
        XCTAssertTrue(shownTexts(in: root).contains("watched: 3"), "\(shownTexts(in: root))")
    }

    /// Parent rebuilds while the row is on screen fire nothing again.
    func testParentRebuildWhileShownDoesNotRefire() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, kind: .lazyStack))
        defer { close(window) }
        probe.parent.wrappedValue = 1
        spin()
        probe.parent.wrappedValue = 2
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 2"), "no structural rebuild")
        XCTAssertEqual(probe.counts, Counts(appear: 1, disappear: 0, taskStarts: 1, taskCancels: 0))
    }

    /// The container going away: one onDisappear, one cancel, also for a
    /// row that already scrolled out and back.
    func testContainerRemovalDisappearsOnce() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, kind: .lazyStack))
        defer { close(window) }
        try scroll(root, toEnd: true)
        try scroll(root, toEnd: false)
        probe.show.wrappedValue = false
        spin()
        print("REAPPEAR container removed: \(probe.counts)")
        XCTAssertEqual(probe.counts, Counts(appear: 2, disappear: 2, taskStarts: 2, taskCancels: 2))
        spin()
        XCTAssertEqual(probe.counts.disappear, 2, "onDisappear fired twice")
    }

    /// Removing the container while row 0 is scrolled out doesn't fire its
    /// onDisappear again.
    func testContainerRemovalWhileScrolledOutDoesNotRefire() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, kind: .lazyStack))
        defer { close(window) }
        try scroll(root, toEnd: true)
        probe.show.wrappedValue = false
        spin()
        XCTAssertEqual(probe.counts, Counts(appear: 1, disappear: 1, taskStarts: 1, taskCancels: 1))
    }
}

// MARK: - Fixtures

private struct Counts: Equatable, CustomStringConvertible {
    var appear = 0, disappear = 0, taskStarts = 0, taskCancels = 0
    var description: String {
        "appear=\(appear) disappear=\(disappear) taskStarts=\(taskStarts) taskCancels=\(taskCancels)"
    }
}

/// Row 0's counts. `.task` bodies run off the main thread, hence the lock.
private final class Probe: @unchecked Sendable {
    private let lock = NSLock()
    private var _counts = Counts()
    var state: Binding<Int>?
    var parent: Binding<Int>!
    var show: Binding<Bool>!

    var counts: Counts { lock.lock(); defer { lock.unlock() }; return _counts }
    func update(_ change: (inout Counts) -> Void) { lock.lock(); change(&_counts); lock.unlock() }
}

/// True while a body is evaluated for a real render (inside a pass).
private var rendering: Bool {
    GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true
}

/// Row 0: a stateful view with onAppear, onDisappear and a `.task` that
/// runs until cancelled.
private struct Watched: View {
    let probe: Probe
    @SwiftOpenUI.State var n = 0
    var body: some View {
        if rendering { probe.state = $n }
        return Text("watched: \(n)")
            .onAppear { probe.update { $0.appear += 1 } }
            .onDisappear { probe.update { $0.disappear += 1 } }
            .task {
                probe.update { $0.taskStarts += 1 }
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000) }
                probe.update { $0.taskCancels += 1 }
            }
    }
}

private enum Kind { case lazyStack, list, grid, tree }

private struct Node: Identifiable {
    let id: Int
    var children: [Node]?
}

private struct Rows: View {
    let probe: Probe
    let kind: Kind
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var show = true
    var body: some View {
        if probe.parent == nil { probe.parent = $count; probe.show = $show }
        let ids = Array(0..<500)
        return VStack {
            // A structural change on every count.
            ForEach(0..<count, id: \.self) { Text("rebuild \($0 + 1)") }
            if show {
                switch kind {
                case .lazyStack:
                    LazyVStack(ids) { row($0) }
                case .list:
                    List { ForEach(ids, id: \.self) { row($0) } }
                case .grid:
                    // A GtkGridView scrolls in a ScrollView, as in SwiftUI.
                    ScrollView { LazyVGrid(columns: 2, data: ids) { row($0) } }
                case .tree:
                    List {
                        OutlineGroup(ids.map { Node(id: $0) }, id: \.id, children: \.children) { row($0.id) }
                    }
                }
            }
        }
    }

    @SwiftOpenUI.ViewBuilder
    private func row(_ n: Int) -> some View {
        if n == 0 {
            Watched(probe: probe)
        } else {
            Text("row \(n)")
        }
    }
}

/// Row 0's modifiers sit right on the row's Text, in no stateful view.
private struct PlainRows: View {
    let probe: Probe
    var body: some View {
        LazyVStack(Array(0..<500)) { n in
            Text("row \(n)")
                .onAppear { if n == 0 { probe.update { $0.appear += 1 } } }
                .onDisappear { if n == 0 { probe.update { $0.disappear += 1 } } }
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

/// Pump GLib and the main dispatch queue (where `.task` bodies are
/// scheduled), long enough for a task to notice it was cancelled.
private func spin() {
    let end = Date().addingTimeInterval(0.2)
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

private func firstWidget(named type: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in
        if found == nil, typeName(w) == type { found = w }
    }
    return found
}

/// Scroll the first scrolled window under `root` to its end or its start.
private func scroll(_ root: Widget, toEnd: Bool) throws {
    let window = try XCTUnwrap(firstWidget(named: "GtkScrolledWindow", in: root), "no scrolled window")
    let adjustment = gtk_scrolled_window_get_vadjustment(OpaquePointer(window))
    // Step, so the list realizes the rows in between, as a user's scroll
    // would.
    for _ in 0..<20 {
        let upper = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
        let target = toEnd ? upper : 0
        let current = gtk_adjustment_get_value(adjustment)
        if abs(current - target) < 1 { break }
        let step = max(abs(target - current) / 2, 200)
        gtk_adjustment_set_value(adjustment, toEnd ? min(current + step, target) : max(current - step, target))
        for _ in 0..<20 { _ = g_main_context_iteration(nil, 0) }
    }
    spin()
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
