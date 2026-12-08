import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #218, #219: a lazy row's views' onAppear and onDisappear run in pairs,
/// with the row: onDisappear only after onAppear, onAppear at most once
/// until the next onDisappear. While scrolling (GtkListView maps and unmaps
/// rows within one main-loop turn), across a parent rebuild while scrolled
/// deep, and for rows with no @State, which re-fire only when they scroll
/// out and back, never on a parent rebuild. Real mapped window, real
/// scrolling.
final class GTK4LazyRowLifecycleTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: Balanced while scrolling (#219)

    func testStatefulRowsBalancedWhileScrolling() throws {
        try assertBalancedWhileScrolling(stateful: true, kind: .lazyVStack)
    }

    func testStatelessRowsBalancedWhileScrolling() throws {
        try assertBalancedWhileScrolling(stateful: false, kind: .lazyVStack)
    }

    func testStatefulListRowsBalancedWhileScrolling() throws {
        try assertBalancedWhileScrolling(stateful: true, kind: .list)
    }

    func testStatelessGridRowsBalancedWhileScrolling() throws {
        try assertBalancedWhileScrolling(stateful: false, kind: .lazyVGrid)
    }

    private func assertBalancedWhileScrolling(stateful: Bool, kind: Kind, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, stateful: stateful, kind: kind))
        defer { close(window) }
        try scroll(root, toFraction: 0.6)
        print("ROWLIFE scrolled \(kind) stateful=\(stateful): \(summary(probe, root))")
        assertBalanced(probe, root, "\(kind) stateful=\(stateful) after scrolling", line: line)
        XCTAssertGreaterThan(probe.counts.count, 50, "didn't scroll far", line: line)
        try scroll(root, toFraction: 0.1)
        assertBalanced(probe, root, "\(kind) stateful=\(stateful) after scrolling back", line: line)
    }

    // MARK: Across a parent rebuild while scrolled deep (#219)

    func testStatefulRowsBalancedAcrossParentRebuildWhileScrolledDeep() throws {
        try assertBalancedAcrossRebuild(stateful: true)
    }

    func testStatelessRowsBalancedAcrossParentRebuildWhileScrolledDeep() throws {
        try assertBalancedAcrossRebuild(stateful: false)
    }

    private func assertBalancedAcrossRebuild(stateful: Bool, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, stateful: stateful, kind: .lazyVStack))
        defer { close(window) }
        try scroll(root, toFraction: 0.6)
        let shownBefore = shownRows(root)
        let before = probe.counts
        probe.parent.wrappedValue = 1
        spin(until: { shownTexts(in: root).contains("rebuild 1") })
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 1"), "no structural rebuild", line: line)
        print("ROWLIFE rebuild stateful=\(stateful): \(summary(probe, root))")
        assertBalanced(probe, root, "stateful=\(stateful) after the rebuild", line: line)
        // The rows shown before and after the rebuild didn't change.
        let kept = shownBefore.intersection(shownRows(root))
        XCTAssertFalse(kept.isEmpty, line: line)
        let changed = kept.filter { probe.counts[$0] != before[$0] }
        XCTAssertTrue(changed.isEmpty, "rows whose counts changed: \(changed.sorted())", line: line)
    }

    // MARK: Rows with no @State (#218)

    func testStatelessRowsDoNotRefireOnParentRebuild() throws {
        try assertNoRefireOnParentRebuild(.lazyVStack)
    }

    func testStatelessListRowsDoNotRefireOnParentRebuild() throws {
        try assertNoRefireOnParentRebuild(.list)
    }

    /// At the top, two parent rebuilds: no row appears again, and the rows
    /// shown throughout fire nothing. (Each rebuild adds a label above the
    /// container, so the rows at the bottom edge go out of view, and
    /// disappear.)
    private func assertNoRefireOnParentRebuild(_ kind: Kind, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, stateful: false, kind: kind))
        defer { close(window) }
        let before = probe.counts
        let shownBefore = shownRows(root)
        XCTAssertEqual(before[0], Counts(appear: 1, disappear: 0), line: line)
        probe.parent.wrappedValue = 1
        spin(until: { shownTexts(in: root).contains("rebuild 1") })
        probe.parent.wrappedValue = 2
        spin(until: { shownTexts(in: root).contains("rebuild 2") })
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 2"), "no structural rebuild", line: line)
        let shownAfter = shownRows(root)
        XCTAssertTrue(shownAfter.isSubset(of: shownBefore), line: line)
        XCTAssertGreaterThan(shownAfter.count, 3, line: line)
        for n in shownAfter {
            XCTAssertEqual(probe.counts[n], before[n], "row \(n) shown throughout", line: line)
        }
        let appearedAgain = probe.counts.filter { $0.value.appear != before[$0.key]?.appear }
        XCTAssertTrue(appearedAgain.isEmpty, "rows that appeared: \(appearedAgain)", line: line)
        assertBalanced(probe, root, "\(kind) after two rebuilds", line: line)
    }

    func testStatelessRowReappearsWhenScrolledBack() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, stateful: false, kind: .lazyVStack))
        defer { close(window) }
        XCTAssertEqual(probe.counts[0], Counts(appear: 1, disappear: 0))
        try scroll(root, toFraction: 1)
        XCTAssertEqual(probe.counts[0], Counts(appear: 1, disappear: 1))
        try scroll(root, toFraction: 0)
        XCTAssertEqual(probe.counts[0], Counts(appear: 2, disappear: 1))
        assertBalanced(probe, root, "after scrolling back")
    }

    /// A row with no @State whose widget is unmapped and mapped again
    /// without being bound again (the list hidden, then shown) disappears
    /// and appears again: the row is rendered again in place.
    func testStatelessRowReappearsWhenItsWidgetIsShownAgain() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe, stateful: false, kind: .lazyVStack))
        defer { close(window) }
        let list = try XCTUnwrap(firstWidget(named: "GtkScrolledWindow", in: root))
        gtk_widget_set_visible(list, 0)
        spin()
        XCTAssertEqual(probe.counts[0], Counts(appear: 1, disappear: 1))
        gtk_widget_set_visible(list, 1)
        spin()
        XCTAssertEqual(probe.counts[0], Counts(appear: 2, disappear: 1))
        assertBalanced(probe, root, "after shown again")
    }

    // MARK: A view never on screen (#285)

    /// The order the flake hit under load, forced: a row is shown (a widget
    /// of it is mapped) while its view's own widget isn't mapped yet, then
    /// the row is hidden. The view was never on screen, so it neither
    /// appears nor disappears: never an `onDisappear` without an
    /// `onAppear`. The row is driven directly: its widget is put in a box
    /// that is never shown, and the row's mapped count is set as
    /// `GTKLazyRowWatch` would.
    func testRowHiddenBeforeItsViewIsMappedRunsNeitherAppearNorDisappear() throws {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
        var appeared = 0, disappeared = 0
        let row = GTKLifecycle()
        let rowAppearance = GTKRowAppearance(row: row)
        row.rowAppearance = rowAppearance
        let unshown = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        g_object_ref_sink(gpointer(unshown))
        defer { g_object_unref(gpointer(unshown)) }
        let widget = widgetFromOpaque(gtkBuildLazyRow(row) {
            gtkRenderView(Text("row 0")
                .onAppear { appeared += 1 }
                .onDisappear { disappeared += 1 })
        })
        gtk_box_append(boxPointer(unshown), widget)

        // Shown: the row's check finds a widget of it mapped.
        row.mappedRowWidgets = 1
        spin()
        XCTAssertTrue(rowAppearance.shown)
        XCTAssertEqual(gtk_widget_get_mapped(widget), 0)
        XCTAssertEqual(appeared, 0, "onAppear waits for its widget to be on screen")

        // Hidden before the view's widget was mapped.
        row.mappedRowWidgets = 0
        rowAppearance.scheduleCheck()
        spin()
        XCTAssertFalse(rowAppearance.shown)
        XCTAssertEqual(appeared, 0, "onAppear of a view never on screen")
        XCTAssertEqual(disappeared, 0, "onDisappear of a view that never appeared")
    }

    /// The order #288's CI hit (GTK 4.14), forced: a view appears through
    /// one widget, a rebuild renders the row again so the view has a new
    /// widget that is never mapped, then the row is hidden. The view did
    /// appear, so it disappears: `onAppear` and `onDisappear` go by the
    /// same record, whichever widget GTK maps or unmaps.
    func testViewThatAppearedDisappearsAfterARebuildGaveItAnUnmappedWidget() throws {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
        var appeared = 0, disappeared = 0
        let row = GTKLifecycle()
        let rowAppearance = GTKRowAppearance(row: row)
        row.rowAppearance = rowAppearance
        func build() -> Widget {
            widgetFromOpaque(gtkBuildLazyRow(row) {
                gtkRenderView(Text("row 0")
                    .onAppear { appeared += 1 }
                    .onDisappear { disappeared += 1 })
            })
        }

        // Shown, its widget on screen in a window: the view appears.
        let window = gtk_window_new()!
        defer { gtk_window_destroy(windowPointer(window)) }
        let onScreen = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_window_set_child(windowPointer(window), onScreen)
        let first = build()
        gtk_box_append(boxPointer(onScreen), first)
        row.mappedRowWidgets = 1
        gtk_window_present(windowPointer(window))
        spin(until: { gtk_widget_get_mapped(first) != 0 && appeared == 1 })
        guard gtk_widget_get_mapped(first) != 0 else {
            throw XCTSkip("window never mapped (no display?)")
        }
        XCTAssertTrue(rowAppearance.shown)
        XCTAssertEqual(appeared, 1)

        // A rebuild renders the row again; the new widget is never mapped,
        // and the first goes away.
        let unshown = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        g_object_ref_sink(gpointer(unshown))
        defer { g_object_unref(gpointer(unshown)) }
        gtk_box_append(boxPointer(unshown), build())
        gtk_box_remove(boxPointer(onScreen), first)
        spin()
        XCTAssertEqual(appeared, 1, "the view appeared once")

        // Hidden.
        row.mappedRowWidgets = 0
        rowAppearance.scheduleCheck()
        spin()
        XCTAssertFalse(rowAppearance.shown)
        XCTAssertEqual(disappeared, 1, "a view that appeared disappears")
        XCTAssertEqual(appeared, disappeared)
    }

    /// Rows each with a TabView: the view on the selected tab appears and
    /// disappears with its row; the view on the tab not selected is never
    /// on screen, so it gets neither, also when its row scrolls out.
    func testViewOnATabNotSelectedNeitherAppearsNorDisappears() throws {
        let shownTab = Probe(), otherTab = Probe()
        let (window, root) = try presented(TabbedRows(shownTab: shownTab, otherTab: otherTab))
        defer { close(window) }
        let shownAtTop = shownRows(root)
        XCTAssertFalse(shownAtTop.isEmpty)
        spin(until: { shownAtTop.allSatisfy { shownTab.counts[$0] != nil } })
        try scroll(root, toFraction: 1)
        let scrolledOut = shownAtTop.subtracting(shownRows(root))
        XCTAssertFalse(scrolledOut.isEmpty, "didn't scroll")
        spin(until: { scrolledOut.allSatisfy { shownTab.counts[$0]?.disappear == 1 } })
        for n in scrolledOut.sorted() {
            XCTAssertEqual(shownTab.counts[n], Counts(appear: 1, disappear: 1), "selected tab, row \(n)")
        }
        XCTAssertTrue(otherTab.counts.isEmpty, "tab not selected: \(otherTab.counts.sorted { $0.key < $1.key })")
    }
}

// MARK: - Assertions

/// Every row: onDisappear only after onAppear, onAppear at most once until
/// the next onDisappear. A row shown now has appeared once more than it
/// disappeared; any other row as often.
private func assertBalanced(_ probe: Probe, _ root: Widget, _ message: String,
                            file: StaticString = #filePath, line: UInt = #line) {
    // The rows decide on idle, or after a frame, whether they are shown:
    // wait for that, up to a timeout. An unbalanced row stays unbalanced.
    spin(until: { let now = imbalance(probe, root); return now.unbalanced.isEmpty && now.notAppeared.isEmpty })
    let (unbalanced, notAppeared) = imbalance(probe, root)
    XCTAssertTrue(unbalanced.isEmpty,
                  "\(message): unbalanced rows \(unbalanced.sorted { $0.key < $1.key }.prefix(20).map { "\($0.key):\($0.value)" })",
                  file: file, line: line)
    XCTAssertTrue(notAppeared.isEmpty, "\(message): shown rows that never appeared \(notAppeared.sorted())",
                  file: file, line: line)
}

/// The rows whose appear and disappear counts don't match whether they are
/// shown, and the shown rows that never appeared.
private func imbalance(_ probe: Probe, _ root: Widget) -> (unbalanced: [Int: Counts], notAppeared: Set<Int>) {
    let shown = shownRows(root)
    let unbalanced = probe.counts.filter { n, c in
        c.appear != c.disappear + (shown.contains(n) ? 1 : 0)
    }
    return (unbalanced, shown.filter { probe.counts[$0] == nil })
}

private func summary(_ probe: Probe, _ root: Widget) -> String {
    var histogram: [String: Int] = [:]
    for c in probe.counts.values { histogram[c.description, default: 0] += 1 }
    return "rows=\(probe.counts.count) shown=\(shownRows(root).count) counts=\(histogram.sorted { $0.key < $1.key })"
}

// MARK: - Fixtures

private struct Counts: Equatable, CustomStringConvertible {
    var appear = 0, disappear = 0
    var description: String { "\(appear)/\(disappear)" }
}

private final class Probe {
    var counts: [Int: Counts] = [:]
    var parent: Binding<Int>!
}

private struct StatefulRow: View {
    let n: Int
    let probe: Probe
    @SwiftOpenUI.State var taps = 0
    var body: some View {
        Text("row \(n)")
            .frame(width: 80, height: 30)
            .onAppear { probe.counts[n, default: Counts()].appear += 1 }
            .onDisappear { probe.counts[n, default: Counts()].disappear += 1 }
    }
}

private struct StatelessRow: View {
    let n: Int
    let probe: Probe
    var body: some View {
        Text("row \(n)")
            .frame(width: 80, height: 30)
            .onAppear { probe.counts[n, default: Counts()].appear += 1 }
            .onDisappear { probe.counts[n, default: Counts()].disappear += 1 }
    }
}

private enum Kind: CustomStringConvertible {
    case lazyVStack, list, lazyVGrid
    var description: String {
        switch self {
        case .lazyVStack: "LazyVStack"
        case .list: "List"
        case .lazyVGrid: "LazyVGrid"
        }
    }
}

private struct Rows: View {
    let probe: Probe
    let stateful: Bool
    let kind: Kind
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        let ids = Array(0..<500)
        return VStack {
            ForEach(0..<count, id: \.self) { Text("rebuild \($0 + 1)") }
            container(ids)
        }
    }

    @SwiftOpenUI.ViewBuilder
    private func row(_ n: Int) -> some View {
        if stateful {
            StatefulRow(n: n, probe: probe)
        } else {
            StatelessRow(n: n, probe: probe)
        }
    }

    @SwiftOpenUI.ViewBuilder
    private func container(_ ids: [Int]) -> some View {
        switch kind {
        case .lazyVStack:
            LazyVStack(ids) { row($0) }
        case .list:
            List { ForEach(ids, id: \.self) { row($0) } }
        case .lazyVGrid:
            ScrollView { LazyVGrid(columns: 2, data: ids) { row($0) } }
        }
    }
}

/// Rows, each a TabView: the selected tab shows "row n", the other
/// "other n"; each view is probed.
private struct TabbedRows: View {
    let shownTab: Probe
    let otherTab: Probe
    var body: some View {
        LazyVStack(Array(0..<200)) { n in
            TabView {
                Tab("Shown") {
                    Text("row \(n)")
                        .onAppear { shownTab.counts[n, default: Counts()].appear += 1 }
                        .onDisappear { shownTab.counts[n, default: Counts()].disappear += 1 }
                }
                Tab("Other") {
                    Text("other \(n)")
                        .onAppear { otherTab.counts[n, default: Counts()].appear += 1 }
                        .onDisappear { otherTab.counts[n, default: Counts()].disappear += 1 }
                }
            }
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

/// Run the main loop for `seconds`.
private func spin(_ seconds: TimeInterval = 0.3) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}

/// Run the main loop until `condition` holds or `timeout` passes, then a
/// little longer, for what follows it on idle.
private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end { spin(0.02) }
    spin()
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

private func firstWidget(named name: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in
        if found == nil, typeName(w) == name { found = w }
    }
    return found
}

/// Scroll, in steps as a user would, to `fraction` of the scrollable
/// range. Each step waits until the rows shown change, so the rows it
/// scrolls past are shown, however slow the machine. The range can change
/// as rows are measured, so the target is reached once it holds across a
/// few turns.
private func scroll(_ root: Widget, toFraction fraction: Double) throws {
    let scrolled = try XCTUnwrap(firstWidget(named: "GtkScrolledWindow", in: root))
    let adj = try XCTUnwrap(gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled)))
    var held = 0
    let end = Date().addingTimeInterval(60)
    while held < 3, Date() < end {
        let range = gtk_adjustment_get_upper(adj) - gtk_adjustment_get_page_size(adj)
        let target = (range * fraction).rounded()
        let current = gtk_adjustment_get_value(adj)
        if abs(current - target) < 1 {
            held += 1
            spin(0.02)
            continue
        }
        held = 0
        let step: Double = max(-300.0, min(300.0, target - current))
        let before = shownRows(root)
        gtk_adjustment_set_value(adj, current + step)
        let stepEnd = Date().addingTimeInterval(2)
        repeat {
            for _ in 0..<20 { _ = g_main_context_iteration(nil, 0) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        } while shownRows(root) == before && Date() < stepEnd
    }
    spin()
}

/// The rows whose label is mapped: the rows shown.
private func shownRows(_ root: Widget) -> Set<Int> {
    var rows: Set<Int> = []
    walk(root) { w in
        guard gtk_widget_get_mapped(w) != 0, gtk_swift_is_label(w) != 0,
              let text = gtk_label_get_text(OpaquePointer(w)),
              case let label = String(cString: text), label.hasPrefix("row "),
              let n = Int(label.dropFirst(4)) else { return }
        rows.insert(n)
    }
    return rows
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
