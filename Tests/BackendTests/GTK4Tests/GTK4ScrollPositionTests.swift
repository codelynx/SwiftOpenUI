import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #216: a parent rebuild recreates a scrolling container, and the new one
/// started at the top. It now keeps its scroll offset when its identity
/// stays, and the rows' appearance (#198) doesn't change across it. Every
/// parent change here is structural (it adds a row above the container).
/// Real mapped window, real scrolling.
final class GTK4ScrollPositionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testLazyVStackKeepsOffsetAcrossParentRebuild() throws {
        try assertOffsetKept(.lazyVStack)
    }

    func testVirtualizedListKeepsOffsetAcrossParentRebuild() throws {
        try assertOffsetKept(.list)
    }

    func testLazyHStackKeepsOffsetAcrossParentRebuild() throws {
        try assertOffsetKept(.lazyHStack)
    }

    func testLazyVGridKeepsOffsetAcrossParentRebuild() throws {
        try assertOffsetKept(.lazyVGrid)
    }

    func testScrollViewKeepsOffsetAcrossParentRebuild() throws {
        try assertOffsetKept(.scrollView)
    }

    func testOutlineGroupKeepsOffsetAcrossParentRebuild() throws {
        try assertOffsetKept(.tree)
    }

    private func assertOffsetKept(_ kind: Kind, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Scroller(probe: probe, kind: kind))
        defer { close(window) }
        let target = try scroll(root, kind: kind, toFraction: 0.6)
        XCTAssertGreaterThan(target, 100, "\(kind) didn't scroll", line: line)
        probe.parent.wrappedValue = 1
        spin()
        let after = try offset(root, kind: kind)
        print("SCROLLKEEP \(kind): before=\(Int(target)) after=\(Int(after))")
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 1"), "no structural rebuild", line: line)
        XCTAssertEqual(after, target, accuracy: 2, "\(kind): offset not kept", line: line)
    }

    /// A container with a new identity is a new container: it starts at the
    /// top.
    func testNewContainerIdentityStartsAtTheTop() throws {
        let probe = Probe()
        let (window, root) = try presented(Scroller(probe: probe, kind: .lazyVStack))
        defer { close(window) }
        _ = try scroll(root, kind: .lazyVStack, toFraction: 0.6)
        probe.identity.wrappedValue = 1
        spin()
        XCTAssertEqual(try offset(root, kind: .lazyVStack), 0, accuracy: 0.5)
    }

    /// #198 across the restore, scrolled to row ~300: no row appears. The
    /// rows in view were never out of view, so they don't appear again (nor
    /// disappear); rows above the restored viewport aren't shown, so they
    /// don't appear.
    ///
    /// The rebuild adds a label above the container, so the viewport gets
    /// shorter (by a font-dependent height): the rows compared are those
    /// fully inside the part of the viewport kept, before and after.
    func testRowLifecycleAcrossParentRebuildWhileScrolledDeep() throws {
        let probe = Probe()
        let (window, root) = try presented(Scroller(probe: probe, kind: .lazyVStack))
        defer { close(window) }
        _ = try scroll(root, kind: .lazyVStack, toFraction: 0.6)
        let offsetBefore = try offset(root, kind: .lazyVStack)
        let heightBefore = viewportHeight(root)
        let boundsBefore = rowBounds(root)
        let before = probe.counts
        probe.parent.wrappedValue = 1
        spin()
        let after = probe.counts
        let offsetAfter = try offset(root, kind: .lazyVStack)
        let heightAfter = viewportHeight(root)
        let kept = min(heightBefore, heightAfter)
        let inView = rowsFullyInView(boundsBefore, height: kept)
        let inViewAfter = rowsFullyInView(rowBounds(root), height: kept)
        print("SCROLLKEEP lifecycle offset before=\(offsetBefore) after=\(offsetAfter) viewport before=\(heightBefore) after=\(heightAfter)")
        XCTAssertEqual(offsetAfter, offsetBefore, accuracy: 0.01, "offset not restored exactly")
        XCTAssertGreaterThan(inView.min() ?? 0, 250)
        XCTAssertGreaterThanOrEqual(inView.count, 3)
        XCTAssertEqual(inViewAfter, inView)
        let appeared = after.filter { $0.value.appear != before[$0.key, default: Counts()].appear }
        let changedInView = inView.filter { after[$0] != before[$0] }
        let disappeared = after.filter { $0.value.disappear != before[$0.key, default: Counts()].disappear }
        print("SCROLLKEEP lifecycle: in view=\(inView.sorted()) counts=\(inView.sorted().map { "\($0):\(after[$0] ?? Counts())" }) appeared=\(appeared.keys.sorted()) disappeared=\(disappeared.count) (never built before: \(disappeared.keys.filter { before[$0] == nil }.count), min \(disappeared.keys.min() ?? -1), max \(disappeared.keys.max() ?? -1))")
        XCTAssertTrue(appeared.isEmpty, "rows that appeared: \(appeared.sorted { $0.key < $1.key })")
        XCTAssertTrue(changedInView.isEmpty, "rows in view whose appearance changed: \(changedInView.sorted())")
        for n in inView {
            XCTAssertGreaterThan(after[n]?.appear ?? 0, after[n]?.disappear ?? 0, "row \(n) not shown")
        }
    }
}

// MARK: - Fixtures

private struct Counts: Equatable, CustomStringConvertible {
    var appear = 0, disappear = 0
    var description: String { "\(appear)/\(disappear)" }
}

private final class Probe {
    var counts: [Int: Counts] = [:]
    var parent: Binding<Int>!
    var identity: Binding<Int>!
}

/// A row with its own appearance counters. Stateful, as the #198 tests'
/// rows: a stateless row's onAppear / onDisappear aren't in a pass in a
/// lazy row, and still fire on map and unmap.
private struct Row: View {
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

private enum Kind: CustomStringConvertible {
    case lazyVStack, list, lazyHStack, lazyVGrid, scrollView, tree
    var horizontal: Bool { self == .lazyHStack }
    var description: String {
        switch self {
        case .lazyVStack: "LazyVStack"
        case .list: "List"
        case .lazyHStack: "LazyHStack"
        case .lazyVGrid: "LazyVGrid"
        case .scrollView: "ScrollView"
        case .tree: "OutlineGroup"
        }
    }
}

private struct Node: Identifiable {
    let id: Int
    var children: [Node]?
}

private struct Scroller: View {
    let probe: Probe
    let kind: Kind
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var identity = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count; probe.identity = $identity }
        let ids = Array(0..<500)
        return VStack {
            ForEach(0..<count, id: \.self) { Text("rebuild \($0 + 1)") }
            container(ids).id(identity)
        }
    }

    @SwiftOpenUI.ViewBuilder
    private func container(_ ids: [Int]) -> some View {
        switch kind {
        case .lazyVStack:
            LazyVStack(ids) { Row(n: $0, probe: probe) }
        case .list:
            List { ForEach(ids, id: \.self) { Row(n: $0, probe: probe) } }
        case .lazyHStack:
            LazyHStack(ids) { Row(n: $0, probe: probe) }
        case .lazyVGrid:
            ScrollView { LazyVGrid(columns: 2, data: ids) { Row(n: $0, probe: probe) } }
        case .scrollView:
            ScrollView { VStack { ForEach(0..<300, id: \.self) { Text("line \($0)").frame(height: 30) } } }
        case .tree:
            List {
                OutlineGroup(ids.map { Node(id: $0) }, id: \.id, children: \.children) { Row(n: $0.id, probe: probe) }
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

private typealias Adjustment = UnsafeMutablePointer<GtkAdjustment>

private func adjustment(_ root: Widget, kind: Kind) throws -> Adjustment {
    var scrolled: Widget?
    walk(root) { w in
        if scrolled == nil, typeName(w) == "GtkScrolledWindow" { scrolled = w }
    }
    let window = OpaquePointer(try XCTUnwrap(scrolled, "no scrolled window"))
    return try XCTUnwrap(kind.horizontal
        ? gtk_scrolled_window_get_hadjustment(window)
        : gtk_scrolled_window_get_vadjustment(window))
}

private func offset(_ root: Widget, kind: Kind) throws -> Double {
    gtk_adjustment_get_value(try adjustment(root, kind: kind))
}

/// Scroll, in steps as a user would, to `fraction` of the scrollable
/// range. Returns the offset reached.
private func scroll(_ root: Widget, kind: Kind, toFraction fraction: Double) throws -> Double {
    let adj = try adjustment(root, kind: kind)
    for _ in 0..<40 {
        let range = gtk_adjustment_get_upper(adj) - gtk_adjustment_get_page_size(adj)
        let target = (range * fraction).rounded()
        let current = gtk_adjustment_get_value(adj)
        if abs(current - target) < 1 { break }
        let step: Double = max(-300.0, min(300.0, target - current))
        gtk_adjustment_set_value(adj, current + step)
        for _ in 0..<20 { _ = g_main_context_iteration(nil, 0) }
    }
    spin()
    return gtk_adjustment_get_value(adj)
}

private func scrolledWindow(_ root: Widget) -> Widget? {
    var scrolled: Widget?
    walk(root) { w in
        if scrolled == nil, typeName(w) == "GtkScrolledWindow" { scrolled = w }
    }
    return scrolled
}

private func viewportHeight(_ root: Widget) -> Float {
    scrolledWindow(root).map { Float(gtk_widget_get_height($0)) } ?? 0
}

/// Each mapped row label's vertical extent in the scrolled window.
private func rowBounds(_ root: Widget) -> [Int: ClosedRange<Float>] {
    guard let scrolled = scrolledWindow(root) else { return [:] }
    var rows: [Int: ClosedRange<Float>] = [:]
    walk(scrolled) { w in
        guard gtk_widget_get_mapped(w) != 0, gtk_swift_is_label(w) != 0,
              let text = gtk_label_get_text(OpaquePointer(w)),
              case let label = String(cString: text), label.hasPrefix("row "),
              let n = Int(label.dropFirst(4)) else { return }
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_bounds(w, scrolled, &bounds) != 0 else { return }
        rows[n] = bounds.origin.y...(bounds.origin.y + bounds.size.height)
    }
    return rows
}

/// The rows wholly inside the top `height` of the viewport.
private func rowsFullyInView(_ bounds: [Int: ClosedRange<Float>], height: Float) -> Set<Int> {
    Set(bounds.filter { $0.value.lowerBound >= 0 && $0.value.upperBound <= height }.keys)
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
