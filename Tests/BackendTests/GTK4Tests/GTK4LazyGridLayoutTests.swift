import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #296: lazy grids on GTK4 apply their GridItem sizes, spacing and
/// alignment. GtkGridView only takes column counts, so the gaps are its
/// `border-spacing` and each cell lays out its view in its slot. The grid
/// stays virtualized and keeps its cells' state. Real mapped window.
final class GTK4LazyGridLayoutTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: Background

    /// The grid and its cells are transparent, as in SwiftUI: a ScrollView's
    /// background shows behind them, not the theme's view background.
    func testTheScrollViewsBackgroundShowsBehindTheGridAndItsCells() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(), GridItem()]) {
                ForEach(0..<4, id: \.self) { Text("cell \($0)").frame(width: 40, height: 20) }
            }
        }
        .background(Color.red))
        defer { close(window) }
        let grid = try XCTUnwrap(findWidget(typeNamed: "GtkGridView", in: root))
        let c0 = try XCTUnwrap(cellFrame(of: "cell 0", in: root))
        let pixels = try XCTUnwrap(renderedPixels(root))
        var origin = graphene_point_t()
        var inRoot = graphene_point_t()
        XCTAssertNotEqual(gtk_widget_compute_point(grid, root, &origin, &inRoot), 0)
        // In cell 0 beside its 40-pt view, and in the grid below the rows.
        let besideView = pixels.at(Double(inRoot.x) + c0.maxX - 4, Double(inRoot.y) + c0.minY + 10)
        let belowRows = pixels.at(Double(inRoot.x) + 20, Double(inRoot.y) + Double(gtk_widget_get_height(grid)) - 4)
        XCTAssertGreaterThan(c0.width, 60, "cell 0 is wider than its view: \(c0)")
        XCTAssertTrue(besideView.isRed, "cell background: \(besideView)")
        XCTAssertTrue(belowRows.isRed, "grid background: \(belowRows)")
    }

    // MARK: Virtualized, and cells keep their state

    func testSwiftUIFormBuildsOnlyTheCellsOnScreen() throws {
        let built = BuiltCells()
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(), GridItem()]) {
                ForEach(0..<5000, id: \.self) { CountedText(index: $0, built: built) }
            }
        })
        defer { close(window) }
        XCTAssertTrue(labelTexts(in: root).contains("cell 0"))
        XCTAssertGreaterThan(built.indices.count, 0)
        XCTAssertLessThan(built.indices.count, 600, "every cell was built: \(built.indices.count)")
        XCTAssertFalse(built.indices.contains(4999))
    }

    func testCellKeepsStateAcrossAParentRebuildAndScrolling() throws {
        let probe = Probe()
        let (window, root) = try presented(StatefulGridParent(probe: probe))
        defer { close(window) }
        probe.counters[0]?.wrappedValue = 5
        spin()
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("extra 0"), "no structural rebuild")
        XCTAssertTrue(labelTexts(in: root).contains("0=5"), "\(labelTexts(in: root).prefix(6))")

        let adjustment = try XCTUnwrap(vadjustment(in: root))
        scroll(adjustment, to: gtk_adjustment_get_upper(adjustment))
        XCTAssertFalse(labelTexts(in: root).contains("0=5"), "cell 0 never left the screen")
        scroll(adjustment, to: 0)
        XCTAssertTrue(labelTexts(in: root).contains("0=5"), "\(labelTexts(in: root).prefix(6))")
    }

    // MARK: Spacing

    func testSpacingTwelveIsTheGapBetweenRowsAndBetweenColumns() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(spacing: 12), count: 3), spacing: 12) {
                ForEach(0..<9, id: \.self) { Text("cell \($0)").frame(height: 20) }
            }
        })
        defer { close(window) }
        let c0 = try XCTUnwrap(cellFrame(of: "cell 0", in: root))
        let c1 = try XCTUnwrap(cellFrame(of: "cell 1", in: root))
        let c2 = try XCTUnwrap(cellFrame(of: "cell 2", in: root))
        let c3 = try XCTUnwrap(cellFrame(of: "cell 3", in: root))
        XCTAssertEqual(c1.minX - c0.maxX, 12, accuracy: 0.5, "column gap: \(c0) \(c1)")
        XCTAssertEqual(c2.minX - c1.maxX, 12, accuracy: 0.5, "column gap: \(c1) \(c2)")
        XCTAssertEqual(c3.minY - c0.maxY, 12, accuracy: 0.5, "row gap: \(c0) \(c3)")
        XCTAssertEqual(c0.minX, 0, accuracy: 0.5, "no gap before the first column")
        XCTAssertEqual(c0.minY, 0, accuracy: 0.5, "no gap before the first row")
    }

    func testZeroSpacingPacksTheCells() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(spacing: 0), count: 2), spacing: 0) {
                ForEach(0..<4, id: \.self) { Text("cell \($0)").frame(height: 20) }
            }
        })
        defer { close(window) }
        let c0 = try XCTUnwrap(cellFrame(of: "cell 0", in: root))
        let c1 = try XCTUnwrap(cellFrame(of: "cell 1", in: root))
        let c2 = try XCTUnwrap(cellFrame(of: "cell 2", in: root))
        XCTAssertEqual(c1.minX - c0.maxX, 0, accuracy: 0.5)
        XCTAssertEqual(c2.minY - c0.maxY, 0, accuracy: 0.5)
    }

    func testLazyHGridSpacingIsTheGapBetweenColumnsAndBetweenRows() throws {
        let (window, root) = try presented(ScrollView(.horizontal) {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(40), spacing: 12), count: 2), spacing: 12) {
                ForEach(0..<6, id: \.self) { Text("cell \($0)").frame(width: 60) }
            }
        })
        defer { close(window) }
        let c0 = try XCTUnwrap(cellFrame(of: "cell 0", in: root))
        let c1 = try XCTUnwrap(cellFrame(of: "cell 1", in: root))
        let c2 = try XCTUnwrap(cellFrame(of: "cell 2", in: root))
        // Cells flow down the rows, then to the next column.
        XCTAssertEqual(c1.minY - c0.maxY, 12, accuracy: 0.5, "row gap: \(c0) \(c1)")
        XCTAssertEqual(c2.minX - c0.maxX, 12, accuracy: 0.5, "column gap: \(c0) \(c2)")
    }

    // MARK: Alignment

    func testTheGridsAlignmentPlacesANarrowCellInItsColumn() throws {
        for (alignment, expected) in [(HorizontalAlignment.leading, 0.0), (.center, 0.5), (.trailing, 1.0)] {
            let (window, root) = try presented(ScrollView {
                LazyVGrid(columns: [GridItem(), GridItem()], alignment: alignment) {
                    Text("narrow")
                    Text("wide").frame(maxWidth: .infinity)
                }
            })
            defer { close(window) }
            let narrow = try XCTUnwrap(viewFrame(of: "narrow", in: root))
            XCTAssertLessThan(narrow.width, narrow.cellWidth / 2, "\(alignment): \(narrow)")
            XCTAssertEqual(narrow.x, (narrow.cellWidth - narrow.width) * expected, accuracy: 1,
                           "\(alignment): \(narrow)")
            let wide = try XCTUnwrap(viewFrame(of: "wide", in: root))
            XCTAssertEqual(wide.x, 0, accuracy: 0.5, "\(alignment): \(wide)")
            XCTAssertEqual(wide.width, wide.cellWidth, accuracy: 0.5, "\(alignment): an expanding cell didn't fill")
        }
    }

    func testAColumnsAlignmentWinsOverTheGrids() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(alignment: .bottomTrailing), GridItem(alignment: .top)],
                      alignment: .leading) {
                Text("a")
                Text("tall").frame(height: 80)
            }
        })
        defer { close(window) }
        let a = try XCTUnwrap(viewFrame(of: "a", in: root))
        XCTAssertEqual(a.x, a.cellWidth - a.width, accuracy: 1, "trailing: \(a)")
        XCTAssertGreaterThan(a.cellHeight, 70, "the row isn't the tall cell's height: \(a)")
        XCTAssertEqual(a.y, a.cellHeight - a.height, accuracy: 1, "bottom: \(a)")
    }

    func testACellIsCenteredInItsRowByDefault() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(), GridItem()]) {
                Text("a")
                Text("tall").frame(height: 80)
            }
        })
        defer { close(window) }
        let a = try XCTUnwrap(viewFrame(of: "a", in: root))
        XCTAssertEqual(a.x, (a.cellWidth - a.width) / 2, accuracy: 1, "\(a)")
        XCTAssertEqual(a.y, (a.cellHeight - a.height) / 2, accuracy: 1, "\(a)")
    }

    /// GTK's theme styles grid cells as icons: 3-pt padding, and a 12-pt
    /// margin and 8-pt spacing on every box in a cell. A lazy grid's cell
    /// is laid out as the same view anywhere else.
    func testAStackInACellIsLaidOutAsElsewhere() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(spacing: 0)], spacing: 0) {
                VStack(spacing: 0) {
                    Text("top")
                    Text("bottom")
                }.frame(maxWidth: .infinity)
            }
        })
        defer { close(window) }
        let grid = try XCTUnwrap(findWidget(typeNamed: "GtkGridView", in: root))
        func frame(_ text: String) throws -> graphene_rect_t {
            var bounds = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(try XCTUnwrap(label(text, in: root)), grid, &bounds), 0)
            return bounds
        }
        let top = try frame("top"), bottom = try frame("bottom")
        XCTAssertEqual(top.minY, 0, accuracy: 0.5, "the cell's view is inset: \(top)")
        XCTAssertEqual(bottom.minY - top.maxY, 0, accuracy: 0.5, "the stack's spacing changed: \(top) \(bottom)")
    }

    // MARK: GridItem sizes

    func testAdaptiveHonorsItsMaximumAndMinimum() throws {
        // A 500-pt window: 200-pt columns fit twice; each column is wider
        // than 210, so the cell is capped at 210.
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 210))]) {
                ForEach(0..<6, id: \.self) { Text("cell \($0)").frame(maxWidth: .infinity) }
            }
        })
        defer { close(window) }
        let cell = try XCTUnwrap(viewFrame(of: "cell 0", in: root))
        XCTAssertGreaterThan(cell.cellWidth, 210, "the column isn't wider than the maximum: \(cell)")
        XCTAssertEqual(cell.width, 210, accuracy: 0.5, "\(cell)")
        XCTAssertEqual(cell.x, (cell.cellWidth - 210) / 2, accuracy: 1, "centered in its column: \(cell)")
        let c0 = try XCTUnwrap(cellFrame(of: "cell 0", in: root))
        let c1 = try XCTUnwrap(cellFrame(of: "cell 1", in: root))
        let c2 = try XCTUnwrap(cellFrame(of: "cell 2", in: root))
        XCTAssertEqual(c1.minY, c0.minY, accuracy: 0.5, "two columns: \(c0) \(c1)")
        XCTAssertGreaterThan(c2.minY, c0.maxY, "two columns, not three: \(c2)")
    }

    func testFixedColumnsAreExactlyThatWideAndPacked() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(.fixed(100), spacing: 10), GridItem(.fixed(100))], alignment: .leading) {
                ForEach(0..<4, id: \.self) { Text("cell \($0)").frame(maxWidth: .infinity) }
            }
        })
        defer { close(window) }
        let v0 = try XCTUnwrap(viewFrame(of: "cell 0", in: root))
        XCTAssertEqual(v0.width, 100, accuracy: 0.5, "\(v0)")
        let c0 = try XCTUnwrap(cellFrame(of: "cell 0", in: root))
        let c1 = try XCTUnwrap(cellFrame(of: "cell 1", in: root))
        XCTAssertEqual(c0.width, 100, accuracy: 0.5, "\(c0)")
        XCTAssertEqual(c1.minX - c0.maxX, 10, accuracy: 0.5, "\(c0) \(c1)")
        let grid = try XCTUnwrap(findWidget(typeNamed: "GtkGridView", in: root))
        XCTAssertEqual(Double(gtk_widget_get_width(grid)), 210, accuracy: 0.5, "the grid is as wide as its columns")
    }

    func testFlexibleHonorsItsMaximum() throws {
        let (window, root) = try presented(ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(maximum: 120)), GridItem(.flexible(maximum: 120))]) {
                ForEach(0..<4, id: \.self) { Text("cell \($0)").frame(maxWidth: .infinity) }
            }
        })
        defer { close(window) }
        let cell = try XCTUnwrap(viewFrame(of: "cell 0", in: root))
        XCTAssertGreaterThan(cell.cellWidth, 120, "\(cell)")
        XCTAssertEqual(cell.width, 120, accuracy: 0.5, "\(cell)")
    }
}

// MARK: - Fixtures

private final class BuiltCells {
    var indices = Set<Int>()
}

private struct CountedText: View {
    let index: Int
    let built: BuiltCells
    var body: some View {
        built.indices.insert(index)
        return Text("cell \(index)").frame(height: 30)
    }
}

private var rendering: Bool {
    GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true
}

private final class Probe {
    var counters: [Int: Binding<Int>] = [:]
    var parent: Binding<Int>!
}

private struct CounterCell: View {
    let index: Int
    let probe: Probe
    @SwiftOpenUI.State var n = 0
    var body: some View {
        if rendering { probe.counters[index] = $n }
        return Text("\(index)=\(n)").frame(height: 40)
    }
}

private struct StatefulGridParent: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("extra \($0)") }
            ScrollView {
                LazyVGrid(columns: [GridItem(), GridItem(), GridItem()], spacing: 4) {
                    ForEach(0..<600, id: \.self) { CounterCell(index: $0, probe: probe) }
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

/// Where the view showing `text` sits in its grid cell (the box the list
/// item holds), and the cell's size.
private struct ViewFrame: CustomStringConvertible {
    let x, y, width, height, cellWidth, cellHeight: Double
    var description: String { "view (\(x), \(y), \(width)x\(height)) in cell \(cellWidth)x\(cellHeight)" }
}

private func viewFrame(of text: String, in root: Widget) -> ViewFrame? {
    guard let label = label(text, in: root) else { return nil }
    // Walk up to the cell view: the child of the cell box, whose parent
    // is the list's row (GtkListItemWidget).
    var view = label
    while let parent = gtk_widget_get_parent(view) {
        if let grand = gtk_widget_get_parent(parent), typeName(grand).contains("ListItem") {
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(view, parent, &bounds) != 0 else { return nil }
            return ViewFrame(
                x: Double(bounds.origin.x), y: Double(bounds.origin.y),
                width: Double(bounds.size.width), height: Double(bounds.size.height),
                cellWidth: Double(gtk_widget_get_width(parent)),
                cellHeight: Double(gtk_widget_get_height(parent)))
        }
        view = parent
    }
    return nil
}

/// The grid cell (the list item widget) holding the view showing `text`,
/// in the grid view's coordinates.
private func cellFrame(of text: String, in root: Widget) -> graphene_rect_t? {
    guard let label = label(text, in: root),
          let grid = findWidget(typeNamed: "GtkGridView", in: root) else { return nil }
    var widget = label
    while let parent = gtk_widget_get_parent(widget) {
        if typeName(widget).contains("ListItem") {
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(widget, grid, &bounds) != 0 else { return nil }
            return bounds
        }
        widget = parent
    }
    return nil
}

/// The root's pixels as rendered (BGRA, premultiplied).
private struct RenderedPixels {
    let bytes: [UInt8]
    let width: Int, height: Int
    struct Pixel: CustomStringConvertible {
        let r, g, b: UInt8
        var isRed: Bool { r > 200 && g < 60 && b < 60 }
        var description: String { "rgb(\(r), \(g), \(b))" }
    }
    func at(_ x: Double, _ y: Double) -> Pixel {
        let i = (min(max(Int(y), 0), height - 1) * width + min(max(Int(x), 0), width - 1)) * 4
        return Pixel(r: bytes[i + 2], g: bytes[i + 1], b: bytes[i])
    }
}

private func renderedPixels(_ widget: Widget) -> RenderedPixels? {
    let width = Int(gtk_widget_get_width(widget)), height = Int(gtk_widget_get_height(widget))
    guard width > 0, height > 0,
          let native = gtk_widget_get_native(widget),
          let renderer = gtk_native_get_renderer(native),
          let paintable = gtk_widget_paintable_new(widget),
          let snapshot = gtk_snapshot_new() else { return nil }
    defer { g_object_unref(gpointer(paintable)) }
    gdk_paintable_snapshot(paintable, snapshot, Double(width), Double(height))
    guard let node = gtk_snapshot_free_to_node(snapshot) else { return nil }
    defer { gsk_render_node_unref(node) }
    guard let texture = gsk_renderer_render_texture(renderer, node, nil) else { return nil }
    defer { g_object_unref(gpointer(texture)) }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
    return RenderedPixels(bytes: bytes, width: width, height: height)
}

extension graphene_rect_t: @retroactive CustomStringConvertible {
    var minX: Double { Double(origin.x) }
    var minY: Double { Double(origin.y) }
    var maxX: Double { Double(origin.x + size.width) }
    var maxY: Double { Double(origin.y + size.height) }
    var width: Double { Double(size.width) }
    public var description: String { "(\(minX), \(minY), \(width)x\(Double(size.height)))" }
}
