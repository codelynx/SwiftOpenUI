import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #5: a modifier on list content applies to each element on GTK4, as in
/// SwiftUI: `VStack { ForEach(1..<5) { Text } .border(.red) }` draws four
/// borders, one per row, not one around them all. Mirrors
/// Win32ModifierDistributionTests (#242). Real mapped window.
final class GTK4ModifierDistributionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private let rows = ["Child 1", "Child 2", "Child 3", "Child 4"]

    func testBorderedForEachInVStack() throws {
        try assertOneBorderPerRow(VStack { ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth) })
    }

    func testBorderedForEachInHStack() throws {
        try assertOneBorderPerRow(HStack { ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth) })
    }

    func testBorderedForEachInZStack() throws {
        try assertOneBorderPerRow(ZStack { ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth) })
    }

    func testBorderedForEachInList() throws {
        try assertOneBorderPerRow(List { ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth) })
    }

    /// A virtualized List (past the lazy threshold): one bordered row per
    /// element, and still only the rows on screen are built.
    func testBorderedForEachInLazyListStaysLazy() throws {
        let count = gtkLazyListRowThreshold + 300
        try withWindow(List { ForEach(1..<(count + 1)) { Text("Child \($0)") }.border(Color.red, width: borderWidth) }) { root in
            let built = labels(in: root).filter { $0.text.hasPrefix("Child ") }
            XCTAssertGreaterThan(built.count, 0, "no rows built")
            XCTAssertLessThan(built.count, count, "every row built: not lazy")
            XCTAssertTrue(built.contains { $0.text == "Child 1" }, "first row not built")
            let enclosing = built.compactMap { enclosingBorder(of: $0.widget, in: root) }
            XCTAssertEqual(enclosing.count, built.count, "a row without a border")
            XCTAssertEqual(Set(enclosing).count, built.count, "rows share a border")
            XCTAssertEqual(borders(in: root).count, built.count, "border count")
        }
    }

    /// A List has a row per view, however its lists are nested or styled, and
    /// a long one has the same rows as a short one.
    func testListRows() {
        func rows<V: View>(_ view: V, line: UInt = #line) -> Int {
            let lazy = gtkListRowBuilders(view), eager = gtkRenderChildren(view)
            for widget in eager { g_object_unref(g_object_ref_sink(gpointer(widget))) }
            XCTAssertEqual(lazy.count, eager.count, "long and short lists differ", line: line)
            XCTAssertEqual(Set(lazy.map(\.path)).count, lazy.count, "rows share a path", line: line)
            return lazy.count
        }
        XCTAssertEqual(rows(ForEach(0..<3) { Text("\($0)") }.foregroundColor(.red)), 3)
        XCTAssertEqual(rows(Group { Text("a"); Text("b") }.bold().border(Color.red)), 2)
        XCTAssertEqual(rows(ForEach(0..<3) { Text("\($0)"); Text("x") }), 6)
        XCTAssertEqual(rows(ForEach(0..<3) { Text("\($0)"); Text("x") }.font(.title)), 6)
        XCTAssertEqual(rows(ForEach(0..<3) { i in if i != 1 { Text("\(i)") } }), 2)
        XCTAssertEqual(rows(ForEach(0..<3) { i in if i != 1 { Text("\(i)").bold() } }), 2)
        XCTAssertEqual(rows(ForEach(0..<3) { i in if i != 1 { Text("\(i)").padding(2) } }), 2)
        XCTAssertEqual(rows(ForEach(0..<3) { i in if i != 0 { Text("\(i)").bold() } }), 2)
        XCTAssertEqual(rows(ForEach(0..<2) { _ in ForEach(0..<3) { Text("\($0)") } }), 6)
        XCTAssertEqual(rows(ForEach(0..<2) { _ in Group { Text("a"); Text("b") }.italic() }), 4)
        XCTAssertEqual(rows(GridRow { Text("a"); Text("b") }), 2)
        XCTAssertEqual(rows(HStack { Text("a"); Text("b") }.bold()), 1)
        XCTAssertEqual(rows(ForEach(0..<3) { i in HStack { Text("\(i)"); Text("x") } }), 3)
        XCTAssertEqual(rows(ForEach(0..<0) { Text("\($0)"); Text("x") }), 0)
    }

    /// A long styled list builds only the rows on screen, each one styled.
    func testStyledForEachInLazyListStaysLazy() throws {
        let count = gtkLazyListRowThreshold + 300
        try withWindow(List { ForEach(1..<(count + 1)) { Text("Child \($0)"); Text("More \($0)") }.foregroundColor(.red) }) { root in
            let built = labels(in: root).filter { $0.text.hasPrefix("Child ") || $0.text.hasPrefix("More ") }
            XCTAssertGreaterThan(built.count, 0, "no rows built")
            XCTAssertLessThan(built.count, count, "every row built: not lazy")
            XCTAssertTrue(built.contains { $0.text == "More 1" }, "the first element's second row not built")
            XCTAssertTrue(built.allSatisfy { !swiftCSSClasses($0.widget).isEmpty }, "a row without the style")
        }
    }

    /// Rows of single views are still made without building their content.
    func testRowsOfSingleViewsAreNotBuiltUpFront() {
        var built = 0
        let rows = gtkListRowBuilders(ForEach(0..<1000) { i -> Text in built += 1; return Text("\(i)") }.bold())
        XCTAssertEqual(rows.count, 1000)
        XCTAssertLessThanOrEqual(built, 1)
    }

    func testBorderedForEachInLazyVStackRow() throws {
        try assertOneBorderPerRow(LazyVStack([0]) { _ in ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth) })
    }

    /// The grid's cells keep the size they were placed at, so the border is
    /// found by its CSS class: the grid adds no other modifier CSS.
    func testBorderedForEachInGrid() throws {
        try withWindow(Grid(horizontalSpacing: 0) {
            ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth)
        }) { root in
            var classed: [Widget] = []
            walk(root) { w in if !swiftCSSClasses(w).isEmpty { classed.append(w) } }
            XCTAssertEqual(classed.count, rows.count, "styled widgets")
            for row in rows {
                let label = try XCTUnwrap(label(showing: row, in: root), "\(row) not shown")
                XCTAssertTrue(classed.contains(label), "\(row) has no border of its own")
            }
        }
    }

    func testBorderedGroupInVStack() throws {
        try assertOneBorderPerRow(
            VStack {
                Group {
                    Text("Child 1")
                    Text("Child 2")
                }.border(Color.red, width: borderWidth)
            },
            rows: ["Child 1", "Child 2"])
    }

    /// Not inside any container: the window's root content.
    func testBorderedForEachAtRoot() throws {
        try assertOneBorderPerRow(ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth))
    }

    /// Among other statements (core splices it; this passed before too).
    func testBorderedForEachAmongStatements() throws {
        try withWindow(VStack {
            Text("head")
            ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth)
        }) { root in
            assertOneBorderPerRow(root, rows: rows)
            let head = try XCTUnwrap(label(showing: "head", in: root))
            XCTAssertNil(enclosingBorder(of: head, in: root), "head is bordered")
        }
    }

    /// Stacked modifiers apply to each row: each row is framed to 80 and
    /// bordered.
    func testFramedAndBorderedForEach() throws {
        try withWindow(VStack {
            ForEach(1..<5) { Text("Child \($0)") }.frame(width: 80).border(Color.red, width: borderWidth)
        }) { root in
            assertOneBorderPerRow(root, rows: rows)
            for border in borders(in: root) {
                XCTAssertGreaterThanOrEqual(gtk_widget_get_width(border), 80, "a row isn't framed")
                XCTAssertLessThan(gtk_widget_get_width(border), 120, "the frame isn't per row")
            }
        }
    }

    /// A modifier over a single view is unchanged; a plain ForEach has no
    /// borders.
    func testSingleViewUnchanged() throws {
        try withWindow(VStack { Text("Child 1").border(Color.red, width: borderWidth) }) { root in
            assertOneBorderPerRow(root, rows: ["Child 1"])
        }
        try withWindow(VStack { ForEach(1..<5) { Text("Child \($0)") } }) { root in
            XCTAssertEqual(borders(in: root).count, 0)
        }
    }

    /// A parent rebuild keeps one border per row and shows the new text.
    func testRebuildKeepsOneBorderPerRow() throws {
        let probe = Probe()
        try withWindow(Rebuilding(probe: probe)) { root in
            assertOneBorderPerRow(root, rows: rows.map { "\($0) v0" })
            probe.version.wrappedValue = 1
            spin()
            assertOneBorderPerRow(root, rows: rows.map { "\($0) v1" })
            probe.version.wrappedValue = 2
            spin()
            assertOneBorderPerRow(root, rows: rows.map { "\($0) v2" })
        }
    }

    /// The descriptor matches the render: the stack's children are the
    /// bordered rows, and a modified list on its own describes as its
    /// bordered elements.
    func testDescriptor() {
        let stack = gtkDescribeView(VStack { ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth) })
        XCTAssertEqual(stack.kind, .vStack)
        XCTAssertEqual(stack.children.map(\.kind), Array(repeating: .border, count: 4))

        let list = gtkDescribeView(ForEach(1..<5) { Text("Child \($0)") }.border(Color.red, width: borderWidth))
        XCTAssertEqual(list.kind, .composite)
        XCTAssertEqual(list.children.map(\.kind), Array(repeating: .border, count: 4))

        let single = gtkDescribeView(Text("Child 1").border(Color.red, width: borderWidth))
        XCTAssertEqual(single.kind, .border)
    }

    // MARK: - Helpers

    private func assertOneBorderPerRow<V: View>(_ view: V, rows: [String]? = nil, line: UInt = #line) throws {
        try withWindow(view) { root in assertOneBorderPerRow(root, rows: rows ?? self.rows, line: line) }
    }

    /// Each of `rows` is shown, in its own border, and there are no others.
    private func assertOneBorderPerRow(_ root: Widget, rows: [String], line: UInt = #line) {
        let shown = rows.compactMap { label(showing: $0, in: root) }
        XCTAssertEqual(shown.count, rows.count, "rows not shown: \(labels(in: root).map(\.text))", line: line)
        XCTAssertEqual(borders(in: root).count, rows.count, "border count", line: line)
        let enclosing = shown.compactMap { enclosingBorder(of: $0, in: root) }
        XCTAssertEqual(enclosing.count, rows.count, "a row without a border", line: line)
        XCTAssertEqual(Set(enclosing).count, rows.count, "rows share a border", line: line)
    }
}

// MARK: - Fixtures

private final class Probe {
    var version: Binding<Int>!
}

private struct Rebuilding: View {
    let probe: Probe
    @SwiftOpenUI.State var version = 0
    var body: some View {
        probe.version = $version
        let version = version
        return VStack { ForEach(1..<5) { Text("Child \($0) v\(version)") }.border(Color.red, width: borderWidth) }
    }
}

// MARK: - Widget helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func withWindow<V: View>(_ view: V, _ body: (Widget) throws -> Void) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    defer {
        gtk_window_destroy(windowPointer(window))
        spin()
    }
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        throw XCTSkip("window never allocated (no compositor?)")
    }
    spin()
    try body(content)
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

private func labels(in root: Widget) -> [(widget: Widget, text: String)] {
    var found: [(Widget, String)] = []
    walk(root) { w in
        if gtk_swift_is_label(w) != 0, let t = gtk_label_get_text(OpaquePointer(w)) { found.append((w, String(cString: t))) }
    }
    return found
}

private func label(showing text: String, in root: Widget) -> Widget? {
    labels(in: root).first { $0.text == text }?.widget
}

/// The border width the tests use: distinct, so a border is told apart
/// from other CSS by what it adds to the size.
private let borderWidth = 6

/// The `gtk-swift-css-N` classes on `widget` (`applyCSSToWidget`'s).
private func swiftCSSClasses(_ widget: Widget) -> [String] {
    guard let classes = gtk_widget_get_css_classes(widget) else { return [] }
    defer { g_strfreev(classes) }
    var found: [String] = []
    var i = 0
    while let c = classes[i] {
        let name = String(cString: c)
        if name.hasPrefix("gtk-swift-css-") { found.append(name) }
        i += 1
    }
    return found
}

private func naturalWidth(_ widget: Widget) -> Int32 {
    var minimum: Int32 = 0
    var natural: Int32 = 0
    gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, &natural, nil, nil)
    return natural
}

/// Whether `widget` has a `.border` from these tests: one of its modifier
/// CSS classes adds `borderWidth` on each side. Other modifier CSS (list
/// backgrounds, a host's transparent box) doesn't.
private func isBordered(_ widget: Widget) -> Bool {
    for name in swiftCSSClasses(widget) {
        let with = naturalWidth(widget)
        gtk_widget_remove_css_class(widget, name)
        let without = widthAfterRestyle(widget, from: with)
        gtk_widget_add_css_class(widget, name)
        _ = widthAfterRestyle(widget, from: without)
        if with - without == Int32(2 * borderWidth) { return true }
    }
    return false
}

/// `widget`'s natural width once a class change is styled: GTK restyles on
/// the next frame. `from` if it doesn't change.
private func widthAfterRestyle(_ widget: Widget, from previous: Int32) -> Int32 {
    gtk_widget_queue_resize(widget)
    let end = Date().addingTimeInterval(0.15)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        let width = naturalWidth(widget)
        if width != previous { return width }
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
    return previous
}

private func borders(in root: Widget) -> [Widget] {
    var found: [Widget] = []
    walk(root) { w in if isBordered(w) { found.append(w) } }
    return found
}

/// The bordered widget `widget` is in (itself or an ancestor below `root`'s
/// window).
private func enclosingBorder(of widget: Widget, in root: Widget) -> Widget? {
    var current: Widget? = widget
    while let c = current {
        if isBordered(c) { return c }
        if c == root { return nil }
        current = gtk_widget_get_parent(c)
    }
    return nil
}
