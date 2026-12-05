import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #192: a lazy row is built after its parent's pass, and used to lose its
/// @State on every parent rebuild, so its `.task` ran again (and looped when
/// it wrote parent state). A lazy row now keeps its state by identity: the
/// item's id (or the item, or its index), like the same row in an eager
/// container. Every parent change here is structural (it adds a row above
/// the container), so the narrow update path can't keep the rows by
/// accident. Real mapped window, main loop pumped.
final class GTK4LazyRowStateTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: State survives a parent rebuild, in every lazy container

    func testLazyVStackRowStateSurvivesParentRebuild() throws {
        try assertRowStateSurvivesParentRebuild(.vstack)
    }

    func testLazyHStackRowStateSurvivesParentRebuild() throws {
        try assertRowStateSurvivesParentRebuild(.hstack)
    }

    func testLazyVGridRowStateSurvivesParentRebuild() throws {
        try assertRowStateSurvivesParentRebuild(.vgrid)
    }

    func testLazyHGridRowStateSurvivesParentRebuild() throws {
        try assertRowStateSurvivesParentRebuild(.hgrid)
    }

    private func assertRowStateSurvivesParentRebuild(_ kind: LazyKind, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(LazyParent(probe: probe, kind: kind))
        defer { close(window) }
        set(probe.counters["a"], 1)
        set(probe.counters["b"], 2)
        set(probe.parent, 1)
        set(probe.parent, 2)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 1"), "no structural rebuild", line: line)
        XCTAssertTrue(shown.contains("a=1"), "\(kind): \(shown)", line: line)
        XCTAssertTrue(shown.contains("b=2"), "\(kind): \(shown)", line: line)
    }

    // MARK: .task

    /// The loop of #192: a lazy row's `.task` writes parent state, which
    /// rebuilt the parent, which rebuilt the row with fresh state, which ran
    /// the task again. On develop it ran about 230 times in half a second.
    func testLazyRowTaskWritingParentStateRunsOnce() throws {
        let probe = Probe()
        let (window, root) = try presented(TaskLoopParent(probe: probe))
        defer { close(window) }
        for _ in 0..<5 { spin() }
        XCTAssertTrue(labelTexts(in: root).contains("row 0"), "the task never rebuilt the parent")
        XCTAssertEqual(probe.taskRuns, 1, "a lazy row's .task re-fired on parent rebuilds")
    }

    // MARK: Identity

    /// An item inserted before a row, then a reorder: each row keeps its own
    /// state, because a row is identified by its item.
    func testKeyedRowsKeepStateAcrossInsertAndReorder() throws {
        let probe = Probe()
        let (window, root) = try presented(KeyedRows(probe: probe))
        defer { close(window) }
        set(probe.counters["a"], 1)
        set(probe.counters["b"], 2)
        probe.items.wrappedValue = ["z", "a", "b"]
        spin()
        var shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("z=0") && shown.contains("a=1") && shown.contains("b=2"), "\(shown)")
        probe.items.wrappedValue = ["b", "z", "a"]
        spin()
        shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("z=0") && shown.contains("a=1") && shown.contains("b=2"), "\(shown)")
    }

    /// Identifiable items are identified by their id, not their value.
    func testIdentifiableRowsFollowTheirId() throws {
        let probe = Probe()
        let (window, root) = try presented(IdentifiedRows(probe: probe))
        defer { close(window) }
        set(probe.counters["one"], 1)
        set(probe.counters["two"], 2)
        // Swap the order and rename item 1: its state stays with id 1.
        probe.records.wrappedValue = [Record(id: 2, name: "two"), Record(id: 1, name: "uno")]
        spin()
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("uno=1") && shown.contains("two=2"), "\(shown)")
    }

    /// A row whose item is removed, and the container rebuilt without it,
    /// starts fresh when the item comes back.
    func testRemovedAndReaddedRowStartsFresh() throws {
        let probe = Probe()
        let (window, root) = try presented(KeyedRows(probe: probe))
        defer { close(window) }
        set(probe.counters["a"], 1)
        set(probe.counters["b"], 2)
        probe.items.wrappedValue = ["b"]
        spin()
        probe.items.wrappedValue = ["a", "b"]
        spin()
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("a=0"), "\(shown)")
        XCTAssertTrue(shown.contains("b=2"), "\(shown)")
    }

    /// Rows of items with no id are identified by position, and same-type
    /// rows keep separate state.
    func testPositionalRowsKeepSeparateState() throws {
        let probe = Probe()
        let (window, root) = try presented(PositionalRows(probe: probe))
        defer { close(window) }
        set(probe.counters["p"], 1)
        set(probe.counters["q"], 2)
        set(probe.parent, 1)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 0"), "no structural rebuild")
        XCTAssertTrue(shown.contains("p=1") && shown.contains("q=2"), "\(shown)")
    }

    /// When the container goes away, so do its rows' state.
    func testRowsStartFreshWhenTheContainerComesBack() throws {
        let probe = Probe()
        let (window, root) = try presented(LazyParent(probe: probe, kind: .vstack))
        defer { close(window) }
        set(probe.counters["a"], 1)
        probe.flag.wrappedValue = false
        spin()
        XCTAssertFalse(labelTexts(in: root).contains { $0.hasPrefix("a=") })
        probe.flag.wrappedValue = true
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("a=0"), "\(labelTexts(in: root))")
    }

    // MARK: List and OutlineGroup rows

    /// A list past the virtualization threshold builds its rows lazily: a
    /// plain row and ForEach rows keep their state.
    func testVirtualizedListRowsKeepState() throws {
        let probe = Probe()
        let (window, root) = try presented(BigList(probe: probe))
        defer { close(window) }
        set(probe.counters["top"], 7)
        set(probe.counters["0"], 1)
        set(probe.counters["1"], 2)
        set(probe.parent, 1)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 0"), "no structural rebuild")
        XCTAssertTrue(shown.contains("top=7"), "\(shown)")
        XCTAssertTrue(shown.contains("0=1") && shown.contains("1=2"), "\(shown)")
    }

    func testOutlineGroupRowsKeepState() throws {
        let probe = Probe()
        let (window, root) = try presented(Tree(probe: probe))
        defer { close(window) }
        set(probe.counters["x"], 1)
        set(probe.counters["y"], 2)
        set(probe.parent, 1)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 0"), "no structural rebuild")
        XCTAssertTrue(shown.contains("x=1") && shown.contains("y=2"), "\(shown)")
    }
}

// MARK: - Fixtures

/// True while a body is evaluated for a real render (inside a pass). GTK
/// also evaluates bodies to describe them, on copies whose state isn't the
/// rendered one.
private var rendering: Bool {
    GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true
}

/// The rows' state, by label, from their latest body.
private final class Probe {
    var counters: [String: Binding<Int>] = [:]
    var parent: Binding<Int>!
    var flag: Binding<Bool>!
    var items: Binding<[String]>!
    var records: Binding<[Record]>!
    var taskRuns = 0
}

private struct Counter: View {
    let label: String
    let probe: Probe
    @SwiftOpenUI.State var n = 0
    var body: some View {
        if rendering { probe.counters[label] = $n }
        return Text("\(label)=\(n)")
    }
}

private enum LazyKind { case vstack, hstack, vgrid, hgrid }

private struct LazyParent: View {
    let probe: Probe
    let kind: LazyKind
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var show = true
    var body: some View {
        if probe.parent == nil { probe.parent = $count; probe.flag = $show }
        let data = ["a", "b"]
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            if show {
                switch kind {
                case .vstack: LazyVStack(data) { Counter(label: $0, probe: probe) }
                case .hstack: LazyHStack(data) { Counter(label: $0, probe: probe) }
                case .vgrid: LazyVGrid(columns: 2, data: data) { Counter(label: $0, probe: probe) }
                case .hgrid: LazyHGrid(rows: 2, data: data) { Counter(label: $0, probe: probe) }
                }
            }
        }
    }
}

private struct TaskRow: View {
    let probe: Probe
    var body: some View {
        Text("task row").task {
            probe.taskRuns += 1
            let runs = probe.taskRuns
            DispatchQueue.main.async { probe.parent.wrappedValue = runs }
        }
    }
}

private struct TaskLoopParent: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            LazyVStack(["x"]) { _ in TaskRow(probe: probe) }
        }
    }
}

private struct KeyedRows: View {
    let probe: Probe
    @SwiftOpenUI.State var items = ["a", "b"]
    var body: some View {
        if probe.items == nil { probe.items = $items }
        return LazyVStack(items) { Counter(label: $0, probe: probe) }
    }
}

private struct Record: Identifiable {
    let id: Int
    let name: String
}

private struct IdentifiedRows: View {
    let probe: Probe
    @SwiftOpenUI.State var records = [Record(id: 1, name: "one"), Record(id: 2, name: "two")]
    var body: some View {
        if probe.records == nil { probe.records = $records }
        return LazyVStack(records) { Counter(label: $0.name, probe: probe) }
    }
}

/// Neither Identifiable nor Hashable.
private struct Plain {
    let label: String
}

private struct PositionalRows: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            LazyVStack([Plain(label: "p"), Plain(label: "q")]) { Counter(label: $0.label, probe: probe) }
        }
    }
}

private struct BigList: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            List {
                Counter(label: "top", probe: probe)
                ForEach(0..<(gtkLazyListRowThreshold + 50), id: \.self) { Counter(label: "\($0)", probe: probe) }
            }
        }
    }
}

private struct Node: Identifiable {
    let id: String
    var children: [Node]?
}

private struct Tree: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            List {
                OutlineGroup([Node(id: "x"), Node(id: "y")], id: \.id, children: \.children) {
                    Counter(label: $0.id, probe: probe)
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
    gtk_window_set_default_size(windowPointer(window), 500, 500)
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

/// Pump GLib and the main dispatch queue (where `.task` writes land).
private func spin() {
    let end = Date().addingTimeInterval(0.1)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}

private func set(_ binding: Binding<Int>?, _ value: Int) {
    binding?.wrappedValue = value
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

/// The text of every mapped label.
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
