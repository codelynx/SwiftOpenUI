import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.onChange(of:)` compares a view's value with that view's own previous
/// value, whichever hosts rebuild and in whatever order.
final class GTK4OnChangeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        clearOnChangeState()
        fired = []
        states = [:]
        loops = 0
    }

    /// A child host rebuilding alone, for state no `.onChange` watches.
    func testChildRebuildAloneFiresNothing() throws {
        try show(Parent())
        set("child.other", 1)
        XCTAssertEqual(fired, [])
        set("child.other", 2)
        XCTAssertEqual(fired, [])
    }

    func testParentRebuildAfterAChildsFiresNothing() throws {
        try show(Parent())
        set("child.other", 1)
        fired = []
        set("parent.other", 1)
        XCTAssertEqual(fired, [])
    }

    /// Real changes fire once, with the view's own old value.
    func testChangesFireOnceWithTheirOldValue() throws {
        try show(Parent())
        set("parent.watched", 11)
        XCTAssertEqual(fired, ["parent 10>11"])
        fired = []
        set("child.watched", 101)
        XCTAssertEqual(fired, ["child 100>101"])
        fired = []
        set("parent.watched", 12)
        XCTAssertEqual(fired, ["parent 11>12"])
    }

    /// Siblings of one type.
    func testSiblingsKeepTheirOwnValues() throws {
        try show(Siblings())
        set("a.watched", 2)
        XCTAssertEqual(fired, ["a 1>2"])
        fired = []
        set("b.other", 1)
        XCTAssertEqual(fired, [])
        set("b.watched", 51)
        XCTAssertEqual(fired, ["b 50>51"])
    }

    /// A view with an `.onChange` appearing before others doesn't shift them.
    func testInsertingAViewFiresNothing() throws {
        try show(Inserting())
        set("inserted", 1)
        XCTAssertEqual(fired, [])
        set("inserted", 0)
        XCTAssertEqual(fired, [])
    }

    /// Two modifiers on one view, and an optional value.
    func testChainedAndOptionalValues() throws {
        try show(Chained())
        set("n", 1)
        XCTAssertEqual(fired.sorted(), ["double 0>2", "n 0>1", "optional nil>1"])
        fired = []
        set("n", 2)
        XCTAssertEqual(fired.sorted(), ["double 2>4", "n 1>2", "optional 1>nil"])
    }

    /// Two views in every container, each with values of its own.
    func testContainersKeepViewsApart() throws {
        try assertApart("VStack") { a, b in VStack { a; b } }
        try assertApart("HStack") { a, b in HStack { a; b } }
        try assertApart("ZStack") { a, b in ZStack { a; b } }
        try assertApart("Group") { a, b in Group { a; b } }
        try assertApart("Group in VStack") { a, b in VStack { Group { a }; Group { b } } }
        try assertApart("modified Group") { a, b in VStack { Group { a; b }.padding() } }
        try assertApart("Form") { a, b in Form { a; b } }
        try assertApart("Section") { a, b in Section("s") { a; b } }
        try assertApart("List") { a, b in List { a; b } }
        try assertApart("ScrollView") { a, b in ScrollView { a; b } }
        try assertApart("Grid") { a, b in Grid { GridRow { a; b } } }
        try assertApart("Grid rows") { a, b in Grid { GridRow { a }; GridRow { b } } }
        try assertApart("LazyVStack") { a, b in LazyVStack { a; b } }
        try assertApart("overlay") { a, b in a.overlay { b } }
        try assertApart("background") { a, b in a.background { b } }
        try assertApart("Section header") { a, b in Section(content: { a }, header: { b }) }
        try assertApart("safeAreaInset") { a, b in a.safeAreaInset(edge: .bottom) { b } }
        try assertApart("DisclosureGroup") { a, b in DisclosureGroup("d", isExpanded: alwaysOpen) { a; b } }
        try assertApart("Button labels") { a, b in VStack { Button(action: {}) { a }; Button(action: {}) { b } } }
        try assertApart("AnyView") { a, b in VStack { AnyView(a); AnyView(b) } }
        try assertApart("GeometryReader") { a, b in GeometryReader { _ in VStack { a; b } } }
        try assertApart("GeometryReader siblings") { a, b in
            HStack { GeometryReader { _ in a }; GeometryReader { _ in b } }
        }
        try assertApart("Menu") { a, b in Menu(content: { b }, label: { a }) }
        try assertApart("DisclosureGroup label") { a, b in
            DisclosureGroup(isExpanded: true, content: { b }, label: { a })
        }
        try assertApart("split view") { a, b in NavigationSplitView { a } detail: { b } }
        try assertApart("TabView") { a, b in TabView { Tab("a") { VStack { a; b } } } }
        try assertApart("NavigationStack") { a, b in NavigationStack { VStack { a; b } } }
    }

    private func assertApart<V: View>(_ name: String, line: UInt = #line,
                                      @ViewBuilder _ wrap: @escaping (Row, Row) -> V) throws {
        fired = []; states = [:]
        clearOnChangeState()
        try show(Pair(wrap: wrap))
        set("pair.other", 1)
        XCTAssertEqual(fired, [], "\(name): fired with nothing changed", line: line)
        fired = []
        set("pair.n", 1)
        XCTAssertEqual(fired.sorted(), ["a 10>11", "b 20>21"], name, line: line)
    }

    /// `@State` in two views of one type survives the parent's rebuild, each
    /// view keeping its own.
    func testTwoChildContainersKeepStateApart() throws {
        try assertStateApart("overlay") { a, b in a.overlay { b } }
        try assertStateApart("safeAreaInset") { a, b in a.safeAreaInset(edge: .bottom) { b } }
        try assertStateApart("split view") { a, b in NavigationSplitView { a } detail: { b } }
        try assertStateApart("three columns") { a, b in
            NavigationSplitView { Text("s") } content: { a } detail: { b }
        }
        try assertStateApart("Menu") { a, b in Menu(content: { b }, label: { a }) }
        try assertStateApart("DisclosureGroup label") { a, b in
            DisclosureGroup(isExpanded: true, content: { b }, label: { a })
        }
        try assertStateApart("Section header") { a, b in Section(content: { a }, header: { b }) }
        try assertStateApart("GeometryReader") { a, b in GeometryReader { _ in VStack { a; b } } }
        try assertStateApart("GeometryReader siblings") { a, b in
            HStack { GeometryReader { _ in a }; GeometryReader { _ in b } }
        }
        try assertStateApart("popover") { a, b in a.popover(isPresented: alwaysOpen) { b } }
        try assertStateApart("fullScreenCover") { a, b in a.fullScreenCover(isPresented: alwaysOpen) { b } }
        try assertStateApart("sheet") { a, b in a.sheet(isPresented: alwaysOpen) { b } }
    }

    private func assertStateApart<V: View>(_ name: String, line: UInt = #line,
                                           @ViewBuilder _ wrap: @escaping (Watcher, Watcher) -> V) throws {
        fired = []; states = [:]
        clearOnChangeState()
        try show(StatePair(wrap: wrap))
        set("a.watched", 2)
        set("b.watched", 51)
        fired = []
        set("pair.other", 1)
        XCTAssertEqual(states["a.watched"]?.wrappedValue, 2, "\(name): a", line: line)
        XCTAssertEqual(states["b.watched"]?.wrappedValue, 51, "\(name): b", line: line)
        XCTAssertEqual(fired, [], name, line: line)
    }

    /// Content that stays open while its presenter rebuilds doesn't disappear.
    func testOpenContentDoesNotDisappear() throws {
        try assertNothingDisappears("popover") { a, b in a.popover(isPresented: alwaysOpen) { b } }
        try assertNothingDisappears("fullScreenCover") { a, b in a.fullScreenCover(isPresented: alwaysOpen) { b } }
        try assertNothingDisappears("sheet") { a, b in a.sheet(isPresented: alwaysOpen) { b } }
        try assertNothingDisappears("GeometryReader") { a, b in GeometryReader { _ in VStack { a; b } } }
    }

    private func assertNothingDisappears<V: View>(_ name: String, line: UInt = #line,
                                                  @ViewBuilder _ wrap: @escaping (Appearing, Appearing) -> V) throws {
        fired = []; states = [:]; appearances = []
        try show(Presenting(content: wrap(Appearing(name: "a"), Appearing(name: "b"))))
        XCTAssertEqual(appearances.sorted(), ["a on", "b on"], name, line: line)
        set("pair.other", 1)
        set("pair.other", 2)
        XCTAssertEqual(appearances.sorted(), ["a on", "b on"], "\(name): after rebuilds", line: line)
    }

    /// A GeometryReader's content follows what it reads itself: its parent's
    /// state, a model, and the environment around it.
    func testGeometryReaderContentFollowsWhatItReads() throws {
        let model = Counter()
        let window = try show(ReadingInGeometry(model: model).environment(\.testLimit, 7))
        // Not the window's title, a label inside it on Wayland.
        let content = try XCTUnwrap(gtk_window_get_child(windowPointer(window)))
        XCTAssertEqual(texts(in: content), ["n 0", "model 0", "limit 7", "sized"])
        for n in 1...3 {
            set("geometry.n", n)
            XCTAssertEqual(texts(in: content), ["n \(n)", "model \(n - 1)", "limit 7", "sized"])
            model.value = n
            spin()
            XCTAssertEqual(texts(in: content), ["n \(n)", "model \(n)", "limit 7", "sized"])
        }
    }

    /// A new size builds the content again, for that size, with its state.
    func testGeometryReaderKeepsStateAcrossSizes() throws {
        let window = try show(Resizing())
        set("a.watched", 2)
        fired = []
        let first = geometryWidth
        XCTAssertGreaterThan(first, 1)
        gtk_window_set_default_size(windowPointer(window), 700, 500)
        let limit = Date().addingTimeInterval(5)
        while geometryWidth == first, Date() < limit { spin(0.02) }
        spin()
        XCTAssertGreaterThan(geometryWidth, first)
        XCTAssertEqual(states["a.watched"]?.wrappedValue, 2)
        XCTAssertEqual(fired, [])
        let builds = geometryBuilds
        spin(0.3)
        XCTAssertEqual(geometryBuilds, builds, "keeps building at one size")
    }

    private func texts(in widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
        var found: [String] = []
        if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
            found.append(String(cString: text))
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child { found += texts(in: c); child = gtk_widget_get_next_sibling(c) }
        return found
    }

    /// An action that changes state settles.
    func testActionChangingStateSettles() throws {
        try show(LoopParent())
        set("loop.other", 1)
        spin(0.3)
        XCTAssertEqual(loops, 0, "actions run with nothing watched changed")
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> UnsafeMutablePointer<GtkWidget> {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 300, 300)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        addTeardownBlock { gtk_window_destroy(windowPointer(window)) }
        spin()
        XCTAssertEqual(fired, [], "fired on the first build")
        XCTAssertEqual(loops, 0, "fired on the first build")
        fired = []
        return window
    }

    private func set(_ name: String, _ value: Int) {
        guard let state = states[name] else { return XCTFail("no state \(name)") }
        state.wrappedValue = value
        spin()
    }

    private func spin(_ seconds: Double = 0.1) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    }
}

private let alwaysOpen = Binding<Bool>(get: { true }, set: { _ in })
nonisolated(unsafe) private var fired: [String] = []
nonisolated(unsafe) private var states: [String: Binding<Int>] = [:]
nonisolated(unsafe) private var loops = 0
/// Only from a build: a describe pass evaluates copies. A parent's rebuild
/// gives the child new storage, so keep the last.
private func expose(_ name: String, _ binding: Binding<Int>) {
    if states[name] == nil || gtkCurrentPassLifecycle()?.recorder.isInPass == true { states[name] = binding }
}

private struct Watcher: View {
    let name: String
    @SwiftOpenUI.State private var watched: Int
    @SwiftOpenUI.State private var other = 0
    init(name: String, start: Int) { self.name = name; _watched = SwiftOpenUI.State(wrappedValue: start) }
    var body: some View {
        expose(name + ".watched", $watched)
        expose(name + ".other", $other)
        let name = name
        // The rows make a change rebuild, not update a text in place.
        return VStack { Text("w \(watched)"); ForEach(0..<other) { Text("row \($0)") } }
            .onChange(of: watched) { fired.append("\(name) \($0)>\($1)") }
    }
}

private struct Parent: View {
    @SwiftOpenUI.State private var watched = 10
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("parent.watched", $watched)
        expose("parent.other", $other)
        return VStack { Watcher(name: "child", start: 100); ForEach(0..<other) { Text("row \($0)") } }
            .onChange(of: watched) { fired.append("parent \($0)>\($1)") }
    }
}

private struct Siblings: View {
    var body: some View { VStack { Watcher(name: "a", start: 1); Watcher(name: "b", start: 50) } }
}

private struct Inserting: View {
    @SwiftOpenUI.State private var inserted = 0
    var body: some View {
        expose("inserted", $inserted)
        return VStack {
            if inserted > 0 { Text("new").onChange(of: 7) { fired.append("new \($0)>\($1)") } }
            Text("x").onChange(of: 20) { fired.append("x \($0)>\($1)") }
            Text("y").onChange(of: 30) { fired.append("y \($0)>\($1)") }
        }
    }
}

private struct LoopChild: View {
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("loop.other", $other)
        return VStack { ForEach(0..<(other % 5)) { Text("row \($0)") } }
            // Capped, so a loop ends the test.
            .onChange(of: 2) { _, _ in loops += 1; if loops < 50 { other += 1 } }
    }
}

private struct LoopParent: View {
    var body: some View {
        VStack { LoopChild(); Text("z").onChange(of: 3) { _, _ in loops += 1 } }.onChange(of: 1) { _, _ in loops += 1 }
    }
}

private struct Chained: View {
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        expose("n", $n)
        let optional: Int? = n == 1 ? 1 : nil
        return Text("n \(n)")
            .onChange(of: n) { fired.append("n \($0)>\($1)") }
            .onChange(of: n * 2) { fired.append("double \($0)>\($1)") }
            .onChange(of: optional) {
                fired.append("optional \($0.map(String.init) ?? "nil")>\($1.map(String.init) ?? "nil")")
            }
    }
}

private struct Row: View {
    let name: String
    let value: Int
    var body: some View {
        let name = name
        return Text(name).onChange(of: value) { fired.append("\(name) \($0)>\($1)") }
    }
}

private struct Pair<V: View>: View {
    let wrap: (Row, Row) -> V
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("pair.n", $n)
        expose("pair.other", $other)
        return VStack { Text("\(n) \(other)"); wrap(Row(name: "a", value: 10 + n), Row(name: "b", value: 20 + n)) }
    }
}

private struct StatePair<V: View>: View {
    let wrap: (Watcher, Watcher) -> V
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("pair.other", $other)
        return VStack { ForEach(0..<other) { Text("row \($0)") }; wrap(Watcher(name: "a", start: 1), Watcher(name: "b", start: 50)) }
    }
}

nonisolated(unsafe) private var appearances: [String] = []
nonisolated(unsafe) private var geometryWidth = 0.0
nonisolated(unsafe) private var geometryBuilds = 0

@Observable private final class Counter: @unchecked Sendable { var value = 0 }

private struct Appearing: View {
    let name: String
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        let name = name
        return Text(name).onAppear { appearances.append("\(name) on") }.onDisappear { appearances.append("\(name) off") }
    }
}

private struct Presenting<V: View>: View {
    let content: V
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("pair.other", $other)
        return VStack { ForEach(0..<other) { Text("row \($0)") }; content }
    }
}

private struct ReadingInGeometry: View {
    let model: Counter
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var unrelated = 0
    var body: some View {
        expose("geometry.n", $n)
        // Read by the body itself, so its inputs are known without `n`.
        _ = unrelated
        return GeometryReader { geometry in
            VStack {
                Text("n \(n)")
                Text("model \(model.value)")
                LimitText()
                Text(geometry.size.width > 1 ? "sized" : "unsized")
            }
        }
    }
}

private struct TestLimitKey: EnvironmentKey { static let defaultValue = 0 }
extension EnvironmentValues {
    fileprivate var testLimit: Int {
        get { self[TestLimitKey.self] }
        set { self[TestLimitKey.self] = newValue }
    }
}

private struct LimitText: View {
    @SwiftOpenUI.Environment(\.testLimit) private var limit
    var body: some View { Text("limit \(limit)") }
}

private struct Resizing: View {
    var body: some View {
        GeometryReader { geometry in
            let _ = (geometryWidth = geometry.size.width, geometryBuilds += 1)
            Watcher(name: "a", start: 1)
        }
    }
}
