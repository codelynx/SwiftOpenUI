import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// RFC #37 step 3 on GTK4: a stateful child keeps its @State / @StateObject
/// across its parent's rebuilds by view identity (ChildStateSlot), replacing
/// the positional cache. Mirrors Win32ChildStateTests (#190). Every parent
/// change is structural (it adds a row), so the narrow update path can't
/// keep the children by accident. Real mapped window, main loop pumped.
final class GTK4ChildStateTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        GTKChildModel.made = 0
        GTKChildModel.madeForDescribe = 0
    }

    /// The RFC's example: without reconciliation the counter reset to 0.
    func testChildCounterSurvivesParentRebuild() throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe))
        defer { close(window) }
        set(probe.counters["c"], 5)
        XCTAssertTrue(labelTexts(in: root).contains("c=5"))
        set(probe.parent, 1)
        set(probe.parent, 2)
        XCTAssertTrue(labelTexts(in: root).contains("row 1"), "no structural rebuild")
        XCTAssertTrue(labelTexts(in: root).contains("c=5"), "\(labelTexts(in: root))")
    }

    /// A sibling an `if` inserts above the child doesn't shift its identity.
    /// (The positional cache moved the state to the inserted sibling.)
    func testInsertedSiblingDoesNotShiftState() throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe))
        defer { close(window) }
        set(probe.counters["c"], 5)
        probe.flag.wrappedValue = true
        spin()
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("banner=0"), "\(shown)")
        XCTAssertTrue(shown.contains("c=5"), "\(shown)")
    }

    func testStateObjectKeepsItsObject() throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe))
        defer { close(window) }
        let object = try XCTUnwrap(probe.objects["o"])
        object.value = 7
        spin()
        set(probe.parent, 1)
        XCTAssertTrue(probe.objects["o"] === object)
        XCTAssertEqual(GTKChildModel.made, 1, "the @StateObject factory ran again for a render")
        XCTAssertTrue(labelTexts(in: root).contains("o obj 7"), "\(labelTexts(in: root))")
        // The object still drives the child after the parent rebuild.
        object.value = 8
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("o obj 8"), "\(labelTexts(in: root))")
    }

    /// Hidden by an `if` and shown again, the child starts fresh.
    func testHiddenChildStartsFresh() throws {
        let probe = Probe()
        let (window, root) = try presented(Hider(probe: probe))
        defer { close(window) }
        set(probe.counters["c"], 5)
        probe.flag.wrappedValue = false
        spin()
        probe.flag.wrappedValue = true
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("c=0"), "\(labelTexts(in: root))")
    }

    /// ForEach rows keep their own state when reordered, or when a row is
    /// inserted before them.
    func testKeyedRowsKeepStateAcrossReorder() throws {
        let probe = Probe()
        let (window, root) = try presented(Rows(probe: probe))
        defer { close(window) }
        set(probe.counters["a"], 1)
        set(probe.counters["c"], 3)
        probe.items.wrappedValue = ["z", "c", "b", "a"]
        spin()
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("a=1"), "\(shown)")
        XCTAssertTrue(shown.contains("b=0"), "\(shown)")
        XCTAssertTrue(shown.contains("c=3"), "\(shown)")
        XCTAssertTrue(shown.contains("z=0"), "\(shown)")
    }

    /// Two tabs of the same type keep separate state across a rebuild: each
    /// tab renders at its own path.
    func testSameTypeTabsKeepSeparateState() throws {
        let probe = Probe()
        let (window, root) = try presented(Tabs(probe: probe))
        defer { close(window) }
        set(probe.counters["t1"], 1)
        set(probe.counters["t2"], 2)
        set(probe.parent, 1)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 0"), "no structural rebuild")
        XCTAssertTrue(shown.contains("t1=1"), "\(shown)")
        XCTAssertTrue(shown.contains("t2=2"), "\(shown)")
    }

    /// Same-type cells of an explicit Grid keep separate state: each row and
    /// cell renders at its own path.
    func testSameTypeGridCellsKeepSeparateState() throws {
        let probe = Probe()
        let (window, root) = try presented(GridCells(probe: probe))
        defer { close(window) }
        set(probe.counters["g1"], 1)
        set(probe.counters["g2"], 2)
        set(probe.counters["g3"], 3)
        set(probe.parent, 1)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 0"), "no structural rebuild")
        for expected in ["g1=1", "g2=2", "g3=3"] {
            XCTAssertTrue(shown.contains(expected), "\(expected) missing: \(shown)")
        }
    }

    /// Same-type stateful views in a Section's header, content and footer
    /// keep separate state: each part renders at its own path.
    func testSectionHeaderContentAndFooterKeepSeparateState() throws {
        let probe = Probe()
        let (window, root) = try presented(SectionParts(probe: probe))
        defer { close(window) }
        set(probe.counters["h"], 1)
        set(probe.counters["b"], 2)
        set(probe.counters["f"], 3)
        set(probe.parent, 1)
        let shown = labelTexts(in: root)
        XCTAssertTrue(shown.contains("row 0"), "no structural rebuild")
        for expected in ["h=1", "b=2", "f=3"] {
            XCTAssertTrue(shown.contains(expected), "\(expected) missing: \(shown)")
        }
    }

    /// The bug the positional cache was added for: TaskModifierView's
    /// `hasStarted` must survive parent rebuilds, or `.task` re-fires.
    func testTaskInChildDoesNotRefireOnParentRebuilds() throws {
        let probe = Probe()
        let (window, root) = try presented(TaskParent(probe: probe))
        defer { close(window) }
        XCTAssertEqual(probe.taskRuns, 1, "the task never ran")
        set(probe.parent, 1)
        set(probe.parent, 2)
        set(probe.parent, 3)
        XCTAssertTrue(labelTexts(in: root).contains("row 2"), "no structural rebuild")
        XCTAssertEqual(probe.taskRuns, 1, ".task re-fired on a parent rebuild")
    }
}

// MARK: - Fixtures

/// True while a body is evaluated for a real render (inside a host's pass).
/// GTK also evaluates bodies to describe them for the narrow update path,
/// on fresh copies whose state isn't the rendered one; those run with no
/// host pass open, so a probe must ignore them.
fileprivate var rendering: Bool {
    GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true
}

/// The children's state, by label, from their latest body.
private final class Probe {
    var counters: [String: Binding<Int>] = [:]
    var objects: [String: GTKChildModel] = [:]
    var parent: Binding<Int>!
    var flag: Binding<Bool>!
    var items: Binding<[String]>!
    var taskRuns = 0
}

final class GTKChildModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var value = 0
    /// Factory runs for real renders.
    nonisolated(unsafe) static var made = 0
    /// Factory runs for the copies GTK builds to describe a body.
    nonisolated(unsafe) static var madeForDescribe = 0
    init() {
        if rendering { GTKChildModel.made += 1 } else { GTKChildModel.madeForDescribe += 1 }
    }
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

private struct Owner: View {
    let label: String
    let probe: Probe
    @SwiftOpenUI.StateObject var model = GTKChildModel()
    var body: some View {
        if rendering { probe.objects[label] = model }
        return Text("\(label) obj \(model.value)")
    }
}

/// The RFC's example, plus a sibling an `if` inserts above the counter.
private struct Parent: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var banner = false
    var body: some View {
        if probe.parent == nil { probe.parent = $count; probe.flag = $banner }
        return VStack {
            Text("parent \(count)")
            if banner { Counter(label: "banner", probe: probe) }
            Counter(label: "c", probe: probe)
            Owner(label: "o", probe: probe)
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
        }
    }
}

private struct Hider: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var show = true
    var body: some View {
        if probe.parent == nil { probe.parent = $count; probe.flag = $show }
        return VStack {
            Text("parent \(count)")
            if show { Counter(label: "c", probe: probe) }
        }
    }
}

private struct Rows: View {
    let probe: Probe
    @SwiftOpenUI.State var items = ["a", "b", "c"]
    var body: some View {
        if probe.items == nil { probe.items = $items }
        return VStack {
            ForEach(items, id: \.self) { Counter(label: $0, probe: probe) }
        }
    }
}

private struct Tabs: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            TabView {
                Tab("One") { Counter(label: "t1", probe: probe) }
                Tab("Two") { Counter(label: "t2", probe: probe) }
            }
        }
    }
}

private struct GridCells: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Counter(label: "g1", probe: probe)
                    Counter(label: "g2", probe: probe)
                }
                GridRow {
                    Counter(label: "g3", probe: probe)
                }
            }
        }
    }
}

private struct SectionParts: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            Section {
                Counter(label: "b", probe: probe)
            } header: {
                Counter(label: "h", probe: probe)
            } footer: {
                Counter(label: "f", probe: probe)
            }
        }
    }
}

private struct TaskChild: View {
    let probe: Probe
    @SwiftOpenUI.State var local = 0
    var body: some View {
        Text("task child \(local)")
            .task { probe.taskRuns += 1 }
    }
}

private struct TaskParent: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            Text("parent \(count)")
            TaskChild(probe: probe)
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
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

/// Pump GLib and the main dispatch queue (where `.task` work runs).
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

/// Every label's text, shown or not (an unselected tab isn't mapped).
private func labelTexts(in widget: Widget) -> [String] {
    var texts: [String] = []
    walk(widget) { w in
        if gtk_swift_is_label(w) != 0, let text = gtk_label_get_text(OpaquePointer(w)) {
            texts.append(String(cString: text))
        }
    }
    return texts
}
