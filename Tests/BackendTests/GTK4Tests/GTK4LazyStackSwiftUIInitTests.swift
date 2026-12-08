import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #296: SwiftUI's `LazyVStack(alignment:spacing:pinnedViews:) { ForEach }`
/// (and LazyHStack) on GTK4. The rows stay virtualized and keep their
/// state; the spacing goes between rows, in the scrollable size too; a row
/// narrower than the stack goes where the alignment says, and a row that
/// expands across the stack still fills it. Real mapped window.
final class GTK4LazyStackSwiftUIInitTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: Virtualized, and rows keep their state

    func testSwiftUIFormBuildsOnlyTheRowsOnScreen() throws {
        let built = BuiltRows()
        let (window, root) = try presented(
            LazyVStack(spacing: 0) {
                ForEach(0..<5000, id: \.self) { CountedText(index: $0, built: built) }
            })
        defer { close(window) }
        XCTAssertTrue(labelTexts(in: root).contains("row 0"))
        XCTAssertGreaterThan(built.indices.count, 0)
        // GtkListView keeps about 200 rows built, however long the list.
        XCTAssertLessThan(built.indices.count, 300, "every row was built: \(built.indices.count)")
        XCTAssertFalse(built.indices.contains(4999))
    }

    func testSwiftUIFormRowKeepsStateAcrossAParentRebuildAndScrolling() throws {
        let probe = Probe()
        let (window, root) = try presented(StatefulRowsParent(probe: probe))
        defer { close(window) }
        probe.counters[0]?.wrappedValue = 5
        spin()
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("extra 0"), "no structural rebuild")
        XCTAssertTrue(labelTexts(in: root).contains("0=5"), "\(labelTexts(in: root).prefix(5))")

        // Scroll row 0 far out of view (its widget is unbound), then back.
        let adjustment = try XCTUnwrap(vadjustment(in: root))
        scroll(adjustment, to: gtk_adjustment_get_upper(adjustment))
        XCTAssertFalse(labelTexts(in: root).contains("0=5"), "row 0 never left the screen")
        scroll(adjustment, to: 0)
        XCTAssertTrue(labelTexts(in: root).contains("0=5"), "\(labelTexts(in: root).prefix(5))")
    }

    // MARK: Spacing

    func testSpacingPutsExactlyThatSpaceBetweenRows() throws {
        let (tight, tightTops) = try rowTops(spacing: 0)
        let (spaced, spacedTops) = try rowTops(spacing: 12)
        // The first row isn't pushed down; each later one is 12 further.
        XCTAssertEqual(spacedTops[0], tightTops[0], accuracy: 0.5)
        for i in 1..<4 {
            let tightGap = tightTops[i] - tightTops[i - 1]
            let spacedGap = spacedTops[i] - spacedTops[i - 1]
            XCTAssertEqual(spacedGap - tightGap, 12, accuracy: 0.5, "between rows \(i - 1) and \(i)")
        }
        // 100 rows: 99 gaps in the scrollable height.
        XCTAssertEqual(spaced - tight, 12 * 99, accuracy: 1)
    }

    func testDefaultSpacingIsTheStackDefault() throws {
        let (tight, _) = try rowTops(spacing: 0)
        let (spaced, _) = try rowTops(spacing: stackDefaultSpacing)
        XCTAssertEqual(spaced - tight, Double(resolveStackSpacing(stackDefaultSpacing) * 99), accuracy: 1)
    }

    func testLazyHStackSpacingPutsExactlyThatSpaceBetweenItems() throws {
        func lefts(_ spacing: Int) throws -> [Double] {
            let (window, root) = try presented(
                LazyHStack(spacing: spacing) {
                    ForEach(0..<4, id: \.self) { Text("item \($0)").frame(width: 60) }
                })
            defer { close(window) }
            let list = try XCTUnwrap(findWidget(typeNamed: "GtkListView", in: root))
            return try (0..<4).map { i -> Double in
                let label = try XCTUnwrap(label("item \(i)", in: root))
                var point = graphene_point_t()
                var origin = graphene_point_t(x: 0, y: 0)
                XCTAssertNotEqual(gtk_widget_compute_point(label, list, &origin, &point), 0)
                return Double(point.x)
            }
        }
        let tight = try lefts(0)
        let spaced = try lefts(12)
        XCTAssertEqual(spaced[0], tight[0], accuracy: 0.5)
        for i in 1..<4 {
            XCTAssertEqual((spaced[i] - spaced[i - 1]) - (tight[i] - tight[i - 1]), 12, accuracy: 0.5)
        }
    }

    // MARK: Alignment

    func testLeadingCenterAndTrailingPlaceANarrowRow() throws {
        for (alignment, expected) in [(HorizontalAlignment.leading, 0.0), (.center, 0.5), (.trailing, 1.0)] {
            let (window, root) = try presented(
                LazyVStack(alignment: alignment) {
                    ForEach(0..<3, id: \.self) { Text("narrow \($0)") }
                    Text("wide").frame(maxWidth: .infinity)
                })
            defer { close(window) }
            let narrow = try XCTUnwrap(rowFrame(of: "narrow 1", in: root))
            XCTAssertLessThan(narrow.width, narrow.cellWidth / 2, "\(alignment): the row filled the cell")
            XCTAssertEqual(narrow.x, (narrow.cellWidth - narrow.width) * expected, accuracy: 1,
                           "\(alignment): \(narrow)")
            let wide = try XCTUnwrap(rowFrame(of: "wide", in: root))
            XCTAssertEqual(wide.x, 0, accuracy: 0.5, "\(alignment)")
            XCTAssertEqual(wide.width, wide.cellWidth, accuracy: 0.5, "\(alignment): a filling row didn't fill")
        }
    }

    func testTheDataInitializerCentersNarrowRows() throws {
        let (window, root) = try presented(LazyVStack(["a", "b"]) { Text("data \($0)") })
        defer { close(window) }
        let row = try XCTUnwrap(rowFrame(of: "data a", in: root))
        XCTAssertLessThan(row.width, row.cellWidth / 2, "the row filled the cell: \(row)")
        XCTAssertEqual(row.x, (row.cellWidth - row.width) / 2, accuracy: 1, "\(row)")
    }

    func testLazyHStackTopCenterAndBottomPlaceAShortItem() throws {
        for (alignment, expected) in [(VerticalAlignment.top, 0.0), (.center, 0.5), (.bottom, 1.0)] {
            let (window, root) = try presented(
                LazyHStack(alignment: alignment) {
                    ForEach(0..<3, id: \.self) { Text("short \($0)") }
                })
            defer { close(window) }
            let item = try XCTUnwrap(rowFrame(of: "short 1", in: root))
            XCTAssertLessThan(item.height, item.cellHeight / 2, "\(alignment): the item filled the cell")
            XCTAssertEqual(item.y, (item.cellHeight - item.height) * expected, accuracy: 1,
                           "\(alignment): \(item)")
        }
    }

    // MARK: Helpers

    /// The scrollable height of 100 20-pt rows, and the first rows' tops
    /// in the list.
    private func rowTops(spacing: Int) throws -> (Double, [Double]) {
        let (window, root) = try presented(
            LazyVStack(spacing: spacing) {
                ForEach(0..<100, id: \.self) { Text("row \($0)").frame(height: 20) }
            })
        defer { close(window) }
        let list = try XCTUnwrap(findWidget(typeNamed: "GtkListView", in: root))
        let tops = try (0..<4).map { i -> Double in
            let label = try XCTUnwrap(label("row \(i)", in: root))
            var point = graphene_point_t()
            var origin = graphene_point_t(x: 0, y: 0)
            XCTAssertNotEqual(gtk_widget_compute_point(label, list, &origin, &point), 0)
            return Double(point.y)
        }
        let adjustment = try XCTUnwrap(vadjustment(in: root))
        return (gtk_adjustment_get_upper(adjustment), tops)
    }
}

// MARK: - Fixtures

private final class BuiltRows {
    var indices = Set<Int>()
}

private struct CountedText: View {
    let index: Int
    let built: BuiltRows
    var body: some View {
        built.indices.insert(index)
        return Text("row \(index)")
    }
}

private var rendering: Bool {
    GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true
}

private final class Probe {
    var counters: [Int: Binding<Int>] = [:]
    var parent: Binding<Int>!
}

private struct CounterRow: View {
    let index: Int
    let probe: Probe
    @SwiftOpenUI.State var n = 0
    var body: some View {
        if rendering { probe.counters[index] = $n }
        return Text("\(index)=\(n)").frame(height: 30)
    }
}

private struct StatefulRowsParent: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("extra \($0)") }
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(0..<300, id: \.self) { CounterRow(index: $0, probe: probe) }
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

private func spin(_ seconds: TimeInterval = 0.1) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}

/// Scroll to `value` and wait until the list has rebound its rows.
private func scroll(_ adjustment: UnsafeMutablePointer<GtkAdjustment>, to value: Double) {
    gtk_adjustment_set_value(adjustment, value)
    spin(0.3)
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

private func findWidget(typeNamed name: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in if found == nil, typeName(w) == name { found = w } }
    return found
}

private func vadjustment(in root: Widget) -> UnsafeMutablePointer<GtkAdjustment>? {
    guard let scrolled = findWidget(typeNamed: "GtkScrolledWindow", in: root) else { return nil }
    return gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled))
}

/// The mapped label showing `text`.
private func label(_ text: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in
        if found == nil, gtk_swift_is_label(w) != 0, gtk_widget_get_mapped(w) != 0,
           let t = gtk_label_get_text(OpaquePointer(w)), String(cString: t) == text {
            found = w
        }
    }
    return found
}

private func labelTexts(in root: Widget) -> [String] {
    var texts: [String] = []
    walk(root) { w in
        if gtk_swift_is_label(w) != 0, gtk_widget_get_mapped(w) != 0,
           let text = gtk_label_get_text(OpaquePointer(w)) {
            texts.append(String(cString: text))
        }
    }
    return texts
}

/// Where the row showing `text` sits in its list cell (the box the list
/// item holds), and the cell's size.
private struct RowFrame: CustomStringConvertible {
    let x, y, width, height, cellWidth, cellHeight: Double
    var description: String { "row (\(x), \(y), \(width)x\(height)) in cell \(cellWidth)x\(cellHeight)" }
}

private func rowFrame(of text: String, in root: Widget) -> RowFrame? {
    guard let label = label(text, in: root) else { return nil }
    // Walk up to the row widget: the child of the cell box, whose parent
    // is the list's row (GtkListItemWidget).
    var row = label
    while let parent = gtk_widget_get_parent(row) {
        if let grand = gtk_widget_get_parent(parent), typeName(grand).contains("ListItem") {
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(row, parent, &bounds) != 0 else { return nil }
            return RowFrame(
                x: Double(bounds.origin.x), y: Double(bounds.origin.y),
                width: Double(bounds.size.width), height: Double(bounds.size.height),
                cellWidth: Double(gtk_widget_get_width(parent)),
                cellHeight: Double(gtk_widget_get_height(parent)))
        }
        row = parent
    }
    return nil
}
