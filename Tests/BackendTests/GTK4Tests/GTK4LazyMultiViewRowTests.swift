import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A row of a lazy stack or grid that is several views is a row for each
/// (docs/proposals/multi-view-bodies.md), and `scrollTo` finds rows that
/// aren't built.
final class GTK4LazyMultiViewRowTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        bindings = [:]; built = []; proxy = nil
    }

    // MARK: - Layout

    func testRowsOfSeveralViews() throws {
        try assertRows(["a", "b", "c"]) { Two(); Text("c") }
        try assertRows(["a", "b", "c"]) { StatefulTwo(); Text("c") }
        try assertRows(["a", "b"]) { StatefulTwo() }
        try assertRows(["a1", "b1", "a2", "b2"]) { ForEach([1, 2], id: \.self) { Text("a\($0)"); Text("b\($0)") } }
        try assertRows(["x1", "|x1", "x2", "|x2"]) { ForEach([1, 2], id: \.self) { Pair(name: "x\($0)") } }
        try assertRows(["1", "3"]) { ForEach([1, 2, 3], id: \.self) { if $0 != 2 { Text("\($0)") } } }
        try assertRows(["x", "c"]) { Text("x"); Empty(); Text("c") }
        try assertRows(["a", "b", "c"]) { AnyView(StatefulTwo()); Text("c") }
    }

    func testSections() throws {
        try assertRows(["a", "b", "1", "c"]) { Section { Text("1") } header: { StatefulTwo() }; Text("c") }
        try assertRows(["h", "a", "b", "f", "c"]) { Sections(); Text("c") }
        try assertRows(["h", "a", "b", "f"]) { Sections() }
    }

    func testModifiersApplyToEachRow() throws {
        let padded = try shown(LazyVStack(spacing: 20) { StatefulTwo().padding(10); Text("c") })
        let written = try shown(LazyVStack(spacing: 20) { Text("a").padding(10); Text("b").padding(10); Text("c") })
        XCTAssertEqual(padded, written)
    }

    /// The data initializer's rows stay one per item.
    func testTheDataInitializer() throws {
        let window = try show(Host { LazyVStack([1, 2]) { Pair(name: "x\($0)") } })
        defer { close(window) }
        XCTAssertEqual(cells(in: window), 2)
        XCTAssertEqual(texts(in: window), ["x1", "|x1", "x2", "|x2"])
    }

    // MARK: - State

    /// 2, 1, then 3 views: the others keep their place and their state.
    func testTheNumberOfViewsChanges() throws {
        func check<V: View>(_ name: String, @ViewBuilder _ content: @escaping () -> V) throws {
            setUp()
            let window = try show(Host(content: content))
            defer { close(window) }
            XCTAssertEqual(texts(in: window), ["k0 0", "k1 0", "sib 0"], name)
            set("sib", 7); set("k0", 3)
            set("count", 1)
            XCTAssertEqual(texts(in: window), ["k0 3", "sib 7"], name)
            XCTAssertEqual(cells(in: window), 2, name)
            set("count", 3)
            XCTAssertEqual(texts(in: window), ["k0 3", "k1 0", "k2 0", "sib 7"], name)
            XCTAssertEqual(cells(in: window), 4, name)
        }
        try check("LazyVStack") { LazyVStack { Counted(); Item(name: "sib") } }
        try check("LazyHStack") { LazyHStack { Counted(); Item(name: "sib") } }
        try check("LazyVGrid") { LazyVGrid(columns: [GridItem(), GridItem()]) { Counted(); Item(name: "sib") } }
        try check("LazyHGrid") { LazyHGrid(rows: [GridItem(), GridItem()]) { Counted(); Item(name: "sib") } }
    }

    /// Rows far down, built only when scrolled to: their state changes show,
    /// the list stays where it is, and they keep it when they come back.
    func testRowsBuiltAfterAScroll() throws {
        let window = try show(Host {
            LazyVStack(spacing: 0) { ForEach(0..<300, id: \.self) { Pair(name: "p\($0)"); Item(name: "i\($0)") } }
        })
        defer { close(window) }
        XCTAssertNil(bindings["i299"], "every row was built")
        let list = { self.all("GtkListView", in: window)[0] }
        scroll(list(), to: 899)
        XCTAssertTrue(texts(in: window).contains("i299 0"))
        let before = offset(of: list())
        XCTAssertGreaterThan(before, 1000)
        set("p299", 5); set("i299", 6)
        XCTAssertTrue(texts(in: window).contains("p299 5"), "\(texts(in: window).suffix(4))")
        XCTAssertTrue(texts(in: window).contains("i299 6"), "\(texts(in: window).suffix(4))")
        XCTAssertEqual(offset(of: list()), before, accuracy: 1)
        scroll(list(), to: 0)
        XCTAssertFalse(texts(in: window).contains("i299 6"), "didn't scroll")
        scroll(list(), to: 899)
        XCTAssertTrue(Set(texts(in: window)).isSuperset(of: ["p299 5", "i299 6"]))
    }

    /// A long stack doesn't build the rows that aren't shown.
    func testUnshownRowsAreNotBuilt() throws {
        let stack = try show(Host { LazyVStack(spacing: 0) { ForEach(0..<5000, id: \.self) { Row(number: $0) } } })
        defer { close(stack) }
        XCTAssertTrue(built.contains(0))
        XCTAssertLessThan(built.count, 1000)
        built = []
        let mixed = try show(Host {
            LazyVStack(spacing: 0) { StatefulTwo(); ForEach(0..<5000, id: \.self) { Row(number: $0) } }
        })
        defer { close(mixed) }
        XCTAssertLessThan(built.count, 1000)
    }

    // MARK: - scrollTo

    func testScrollTo() throws {
        func check<V: View>(_ name: String, _ id: AnyHashable, _ text: String, not hidden: String? = nil,
                            @ViewBuilder _ content: @escaping () -> V) throws {
            setUp()
            let window = try show(Host { ScrollViewReader { reader in
                let _ = proxy = reader
                content()
            } })
            defer { close(window) }
            XCTAssertFalse(visible(text, in: window), "\(name): shown before")
            proxy?.scrollTo(id)
            for _ in 0..<4 { spin() }
            XCTAssertTrue(visible(text, in: window), "\(name): not shown")
            XCTAssertFalse(visible("p0 0", in: window), "\(name): didn't scroll")
        }
        try check("split rows", 250, "p250 0") {
            LazyVStack(spacing: 0) { ForEach(0..<300, id: \.self) { Pair(name: "p\($0)") } }
        }
        try check("rows of one view", 250, "i250 0") {
            LazyVStack(spacing: 0) { ForEach(0..<300, id: \.self) { Item(name: "i\($0)") } }
        }
        try check("a section", 250, "p250 0") {
            LazyVStack(spacing: 0) { Section { ForEach(0..<300, id: \.self) { Pair(name: "p\($0)") } } header: { Text("h") } }
        }
        try check("a LazyHStack", 250, "p250 0") {
            LazyHStack(spacing: 0) { ForEach(0..<300, id: \.self) { Pair(name: "p\($0)") } }
        }
        try check("data", 250, "p250 0") { LazyVStack(Array(0..<300)) { Pair(name: "p\($0)") } }
        try check("a grid", 250, "p250 0") {
            ScrollView { LazyVGrid(columns: [GridItem(), GridItem()]) { ForEach(0..<300, id: \.self) { Pair(name: "p\($0)") } } }
        }
        try check("in a ScrollView", 250, "p250 0") {
            ScrollView { LazyVStack(spacing: 0) { ForEach(0..<300, id: \.self) { Pair(name: "p\($0)") } } }
        }
    }

    // MARK: - Helpers

    private typealias Widget = UnsafeMutablePointer<GtkWidget>

    /// In each lazy container, `content` is laid out as `rows` written out.
    private func assertRows<V: View>(_ rows: [String], line: UInt = #line, @ViewBuilder _ content: @escaping () -> V) throws {
        let written = ForEach(rows, id: \.self) { Text($0) }
        let two = [GridItem(), GridItem()]
        XCTAssertEqual(try shown(LazyVStack(spacing: 20, content: content)), try shown(LazyVStack(spacing: 20) { written }), "LazyVStack", line: line)
        XCTAssertEqual(try shown(LazyHStack(spacing: 20, content: content)), try shown(LazyHStack(spacing: 20) { written }), "LazyHStack", line: line)
        XCTAssertEqual(try shown(LazyVGrid(columns: two, content: content)), try shown(LazyVGrid(columns: two) { written }), "LazyVGrid", line: line)
        XCTAssertEqual(try shown(LazyHGrid(rows: two, content: content)), try shown(LazyHGrid(rows: two) { written }), "LazyHGrid", line: line)
    }

    /// The labels, each with its place, in a host of their own.
    private func shown<V: View>(_ view: V) throws -> [String] {
        let window = try show(Host { view })
        defer { close(window) }
        return labels(in: window).map { label in
            var bounds = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(label, window, &bounds), 0)
            return "\(text(label)) \(Int(bounds.origin.x.rounded())),\(Int(bounds.origin.y.rounded()))"
        }
    }

    private func set(_ name: String, _ value: Int, line: UInt = #line) {
        guard let binding = bindings[name] else { return XCTFail("no \(name)", line: line) }
        binding.wrappedValue = value
        spin(); spin()
    }

    private func show<V: View>(_ view: V) throws -> Widget {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 420, 320)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        spin()
        return window
    }

    private func close(_ window: Widget) { gtk_window_destroy(windowPointer(window)) }

    private func scroll(_ list: Widget, to index: Int) {
        gtk_list_view_scroll_to(OpaquePointer(list), guint(index), GTK_LIST_SCROLL_NONE, nil)
        for _ in 0..<4 { spin() }
    }

    private func offset(of list: Widget) -> Double {
        gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(OpaquePointer(gtk_widget_get_parent(list)!)))
    }

    private func all(_ type: String, in root: Widget) -> [Widget] {
        var found = gtkTestWidgetTypeName(root) == type ? [root] : []
        var child = gtk_widget_get_first_child(root)
        while let c = child { found += all(type, in: c); child = gtk_widget_get_next_sibling(c) }
        return found
    }

    /// The rows or cells that hold something.
    private func cells(in window: Widget) -> Int {
        (all("GtkListItemWidget", in: window) + all("GtkGridViewChild", in: window)).filter { !all("GtkLabel", in: $0).isEmpty }.count
    }

    private func labels(in window: Widget) -> [Widget] {
        (gtk_window_get_child(windowPointer(window)).map { all("GtkLabel", in: $0) } ?? []).filter { gtk_widget_get_mapped($0) != 0 }
    }
    private func text(_ label: Widget) -> String { String(cString: gtk_label_get_text(OpaquePointer(label))) }
    private func texts(in window: Widget) -> [String] { labels(in: window).map(text) }

    /// Whether the label with `text` is inside the window, not only built.
    private func visible(_ text: String, in window: Widget) -> Bool {
        labels(in: window).contains { label in
            var bounds = graphene_rect_t()
            guard self.text(label) == text, gtk_widget_compute_bounds(label, window, &bounds) != 0 else { return false }
            return bounds.origin.y > -1 && bounds.origin.y + bounds.size.height < Float(gtk_widget_get_height(window)) + 1
                && bounds.origin.x > -1 && bounds.origin.x + bounds.size.width < Float(gtk_widget_get_width(window)) + 1
        }
    }

    private func spin() { settleWindows(atLeast: 0.03) }
}

nonisolated(unsafe) private var bindings: [String: Binding<Int>] = [:]
nonisolated(unsafe) private var built: Set<Int> = []
nonisolated(unsafe) private var proxy: ScrollViewProxy?
private func keep(_ name: String, _ binding: Binding<Int>) {
    if gtkCurrentPassLifecycle()?.recorder.isInPass == true { bindings[name] = binding }
}

private struct Host<V: View>: View {
    @SwiftOpenUI.State private var n = 0
    let content: () -> V
    init(@ViewBuilder content: @escaping () -> V) { self.content = content }
    var body: some View { content() }
}
private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct StatefulTwo: View {
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View { Text("a"); Text("b") }
}
private struct Empty: View { var body: some View { EmptyView() } }
private struct Sections: View {
    @SwiftOpenUI.State private var n = 0
    var body: some View { Section { Two() } header: { Text("h") } footer: { Text("f") } }
}
private struct Row: View {
    let number: Int
    var body: some View { built.insert(number); return Text("row \(number)") }
}
private struct Counted: View {
    @SwiftOpenUI.State private var count = 2
    var body: some View {
        keep("count", $count)
        return ForEach(Array(0..<count), id: \.self) { Item(name: "k\($0)") }
    }
}
private struct Item: View {
    let name: String
    @SwiftOpenUI.State private var n = 0
    var body: some View { keep(name, $n); return Text("\(name) \(n)") }
}
private struct Pair: View {
    let name: String
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View {
        let _ = keep(name, $n)
        Text(name.hasPrefix("x") ? name : "\(name) \(n)")
        Text("|\(name)")
    }
}
