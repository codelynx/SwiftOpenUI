import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A Grid's rows and cells keep their own state when others are inserted,
/// removed or reordered, and `.onChange` doesn't compare them with each
/// other.
final class GTK4GridIdentityTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testCellsOfARow() throws {
        try assertCellsKeepTheirState("ForEach") { ids, _ in
            Grid { GridRow { ForEach(ids, id: \.self) { Cell(id: $0) } } }
        }
        try assertCellsKeepTheirState("after an if", moves: false) { _, banner in
            Grid { GridRow { if banner { Text("new") }; Cell(id: 1); Cell(id: 2) } }
        }
        try assertCellsKeepTheirState("two views per element") { ids, _ in
            Grid { GridRow { ForEach(ids, id: \.self) { id in Text("x"); Cell(id: id) } } }
        }
        try assertCellsKeepTheirState("auto-wrap, two views per element") { ids, _ in
            Grid(columns: 2) { ForEach(ids, id: \.self) { id in Text("x"); Cell(id: id) } }
        }
        try assertCellsKeepTheirState("in a styled GridRow") { ids, _ in
            Grid { GridRow { ForEach(ids, id: \.self) { Cell(id: $0) } }.bold().padding(2) }
        }
        try assertCellsKeepTheirState("in a styled Group") { ids, _ in
            Grid { GridRow { Group { ForEach(ids, id: \.self) { Cell(id: $0) } }.bold() } }
        }
    }

    func testRows() throws {
        try assertCellsKeepTheirState("ForEach") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in GridRow { Text("r"); Cell(id: id) } } }
        }
        try assertCellsKeepTheirState("after an if", moves: false) { _, banner in
            Grid { if banner { Divider() }; GridRow { Cell(id: 1) }; GridRow { Cell(id: 2) } }
        }
        try assertCellsKeepTheirState("in a Group") { ids, _ in
            Grid { Group { ForEach(ids, id: \.self) { id in GridRow { Text("r"); Cell(id: id) } } } }
        }
        try assertCellsKeepTheirState("in an if in a ForEach") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in if id < 9 { GridRow { Text("r"); Cell(id: id) } } } }
        }
    }

    /// A cell that expands takes the GtkGrid layout, which mustn't render the
    /// cells a second time.
    func testBesideAnExpandingCell() throws {
        try assertCellsKeepTheirState("Spacer") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in GridRow { Cell(id: id); Spacer() } } }
        }
        try assertCellsKeepTheirState("two rows per element") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in GridRow { Text("r"); Cell(id: id) }; Divider() } }
        }
        try assertCellsKeepTheirState("columns, Spacer") { ids, _ in
            Grid(columns: 2) { ForEach(ids, id: \.self) { Cell(id: $0) }; Spacer() }
        }
    }

    /// Outside a Grid, a row's cells are its stack's.
    func testRowOutsideAGrid() throws {
        try assertCellsKeepTheirState("ForEach") { ids, _ in GridRow { ForEach(ids, id: \.self) { Cell(id: $0) } } }
        try assertCellsKeepTheirState("in a stack") { ids, banner in
            VStack { Text("t"); GridRow { if banner { Text("new") }; ForEach(ids, id: \.self) { Cell(id: $0) } } }
        }
    }

    /// Lists inside lists are all split into rows.
    func testRowsInNestedLists() {
        func cells<V: View>(_ view: V) -> Int {
            let widget = widgetFromOpaque(gtkRenderView(view))
            g_object_ref_sink(gpointer(widget))
            defer { g_object_unref(gpointer(widget)) }
            var count = 0
            var child = gtk_widget_get_first_child(widget)
            while let c = child { count += 1; child = gtk_widget_get_next_sibling(c) }
            return count
        }
        let row = GridRow { Text("a"); Text("b") }
        XCTAssertEqual(cells(Grid { row }), 2)
        XCTAssertEqual(cells(Grid { ForEach(0..<2) { _ in row; Divider() } }), 6)
        XCTAssertEqual(cells(Grid { ForEach(0..<2) { i in if i < 9 { row } } }), 4)
        XCTAssertEqual(cells(Grid { ForEach(0..<2) { _ in Group { row; row } } }), 8)
        XCTAssertEqual(cells(Grid { ForEach(0..<2) { _ in ForEach(0..<2) { _ in row } } }), 8)
    }

    /// Each view is a cell, however the lists around it are nested: in a
    /// GridRow and in an auto-wrap Grid, in both of Grid's layouts (a Spacer
    /// picks the GtkGrid one).
    func testCellsInNestedLists() throws {
        try assertRows([["a1", "b1", "a2", "b2"], ["w", "x", "y", "z"]], Grid {
            GridRow { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") } }
            GridRow { Text("w"); Text("x"); Text("y"); Text("z") }
        })
        try assertRows([["a", "b1", "c", "b2"]], Grid {
            GridRow { Text("a"); ForEach([1, 2], id: \.self) { i in Text("b\(i)"); if i == 1 { Text("c") } } }
        })
        try assertRows([["a13", "a14", "a23", "a24"]], Grid {
            GridRow { ForEach([1, 2], id: \.self) { i in ForEach([3, 4], id: \.self) { Text("a\(i)\($0)") } } }
        })
        try assertRows([["a1", "b1", "a2", "b2"]], Grid {
            GridRow { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") }; Spacer() }
        })
        try assertRows([["a1", "b"], ["a2"]], Grid(columns: 2) {
            ForEach([1, 2], id: \.self) { i in Text("a\(i)"); if i == 1 { Text("b") } }
        })
        try assertRows([["a13", "a14", "a23"], ["a24"]], Grid(columns: 3) {
            ForEach([1, 2], id: \.self) { i in ForEach([3, 4], id: \.self) { Text("a\(i)\($0)") } }
        })
    }

    /// A style over a list applies to each cell; a view that isn't a list
    /// stays one cell, and a span is kept.
    func testStyledListsAndSingleCells() throws {
        try assertRows([["a", "b", "c"]], Grid { GridRow { Group { Text("a"); Text("b") }.bold(); Text("c") } })
        try assertRows([["a", "b", "c"]], Grid {
            GridRow { Group { Text("a"); Text("b") }.italic().foregroundColor(.red); Text("c") }
        })
        try assertRows([["a", "b"], ["c"]], Grid(columns: 2) { Group { Text("a"); Text("b"); Text("c") }.font(.title) })
        try assertRows([["a", "c"]], Grid { GridRow { HStack { Text("a") }.bold(); Text("c") } })
        try assertRows([["a", "b"], ["c", "d"]], Grid(columns: 2) {
            GridRow { Text("a"); Text("b"); Text("c") }; Text("d")
        })
        try assertRows([["a"]], Grid { GridRow { Text("a"); ForEach([1], id: \.self) { i in if i > 1 { Text("b") } } } })
        // The span moves c to the third column, under y.
        let window = try show(Grid {
            GridRow { ForEach([1], id: \.self) { _ in Text("a").gridCellColumns(2); Text("c") } }
            GridRow { Text("w"); Text("x"); Text("y") }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        let x = Dictionary(uniqueKeysWithValues: labels(in: window).map { ($0.text, $0.x) })
        XCTAssertEqual(try XCTUnwrap(x["c"]), try XCTUnwrap(x["y"]), accuracy: 6)
        XCTAssertGreaterThan(try XCTUnwrap(x["c"]), try XCTUnwrap(x["x"]))
    }

    /// A modifier on a whole GridRow applies to each cell, and the row stays
    /// a row, as measured in SwiftUI on macOS 27.3.1.
    func testModifiedRowsStayRows() throws {
        try assertRows([["a", "b"], ["c", "d"]], Grid {
            GridRow { Text("a"); Text("b") }.foregroundColor(.red); GridRow { Text("c"); Text("d") }
        })
        try assertRows([["a", "b"], ["c", "d"]], Grid {
            GridRow { Text("a"); Text("b") }.padding(10); GridRow { Text("c"); Text("d") }
        })
        try assertRows([["a1", "b1"], ["a2", "b2"]], Grid {
            ForEach([1, 2], id: \.self) { i in GridRow { Text("a\(i)"); Text("b\(i)") } }.bold()
        })
        try assertRows([["a1", "b1", "a2", "b2"]], Grid {
            GridRow { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") } }.italic().opacity(0.5)
        })
        // Padding goes around each cell, so the cells are 20 further apart.
        func gap<V: View>(_ grid: V) throws -> Double {
            let window = try show(grid)
            defer { gtk_window_destroy(windowPointer(window)) }
            let x = Dictionary(uniqueKeysWithValues: labels(in: window).map { ($0.text, $0.x) })
            return try XCTUnwrap(x["b"]) - XCTUnwrap(x["a"])
        }
        let row = GridRow { Text("a"); Text("b") }
        XCTAssertEqual(try gap(Grid { row.padding(10) }), try gap(Grid { row }) + 20, accuracy: 0.6)
        // A cell's span is kept: c is in the third column, with y.
        let window = try show(Grid {
            GridRow { Text("a").gridCellColumns(2); Text("c") }.foregroundColor(.red).padding(1)
            GridRow { Text("w"); Text("x"); Text("y") }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        let x = Dictionary(uniqueKeysWithValues: labels(in: window).map { ($0.text, $0.x) })
        XCTAssertEqual(try XCTUnwrap(x["c"]), try XCTUnwrap(x["y"]), accuracy: 6)
    }

    /// The labels of `grid`, by row from the top, left to right.
    private func assertRows<V: View>(_ expected: [[String]], _ grid: Grid<V>, line: UInt = #line) throws {
        let window = try show(grid)
        defer { gtk_window_destroy(windowPointer(window)) }
        var rows: [(y: Double, cells: [(text: String, x: Double)])] = []
        for label in labels(in: window).sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            // Rows are a line of text apart; italics may differ by a pixel.
            if let last = rows.last, label.y - last.y < 8 {
                rows[rows.count - 1].cells.append((label.text, label.x))
            } else {
                rows.append((label.y, [(label.text, label.x)]))
            }
        }
        XCTAssertEqual(rows.map { $0.cells.sorted { $0.x < $1.x }.map(\.text) }, expected, line: line)
    }

    private func show<V: View>(_ view: V) throws -> UnsafeMutablePointer<GtkWidget> {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        spin()
        return window
    }

    /// Every label in `window` and its text's center, in the window.
    private func labels(in window: UnsafeMutablePointer<GtkWidget>) -> [(text: String, x: Double, y: Double)] {
        func walk(_ widget: UnsafeMutablePointer<GtkWidget>) -> [(text: String, x: Double, y: Double)] {
            var found: [(text: String, x: Double, y: Double)] = []
            if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
                var bounds = graphene_rect_t()
                XCTAssertNotEqual(gtk_widget_compute_bounds(widget, window, &bounds), 0)
                found.append((String(cString: text), Double(bounds.origin.x + bounds.size.width / 2),
                              Double(bounds.origin.y + bounds.size.height / 2)))
            }
            var child = gtk_widget_get_first_child(widget)
            while let c = child { found += walk(c); child = gtk_widget_get_next_sibling(c) }
            return found
        }
        return gtk_window_get_child(windowPointer(window)).map(walk) ?? []
    }

    /// `moves`: the view follows the ids; otherwise only the `if` changes.
    private func assertCellsKeepTheirState<V: View>(
        _ name: String, moves: Bool = true, line: UInt = #line,
        @ViewBuilder _ make: @escaping ([Int], Bool) -> V
    ) throws {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let changes: [(String, [Int], Bool)] = [
            ("insert", [0, 1, 2], true), ("reorder", [2, 1], false), ("remove", [2], false),
        ]
        for (change, ids, banner) in moves ? changes : [("if", [1, 2], true)] {
            (setIDs, setBanner, states, fired) = (nil, nil, [:], [])
            let window = gtk_window_new()!
            defer { gtk_window_destroy(windowPointer(window)) }
            gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Host(make: make))))
            gtk_window_present(windowPointer(window))
            spin()
            for id in [1, 2] { try XCTUnwrap(states[id], line: line).wrappedValue = id * 10 }
            spin()
            XCTAssertEqual(cells(in: window), ["c1=10", "c2=20"], "\(name), before", line: line)
            fired = []
            setIDs?.wrappedValue = ids
            setBanner?.wrappedValue = banner
            spin()
            XCTAssertEqual(cells(in: window), ids.sorted().map { "c\($0)=\($0 * 10)" }, "\(name), \(change)", line: line)
            XCTAssertEqual(fired, [], "\(name), \(change): onChange", line: line)
        }
    }

    private func cells(in widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
        func walk(_ widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
            var found: [String] = []
            if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
                found.append(String(cString: text))
            }
            var child = gtk_widget_get_first_child(widget)
            while let c = child { found += walk(c); child = gtk_widget_get_next_sibling(c) }
            return found
        }
        return walk(widget).filter { $0.hasPrefix("c") }.sorted()
    }

    private func spin() {
        let end = Date().addingTimeInterval(0.06)
        while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    }
}

nonisolated(unsafe) private var setIDs: Binding<[Int]>?
nonisolated(unsafe) private var setBanner: Binding<Bool>?
nonisolated(unsafe) private var states: [Int: Binding<Int>] = [:]
nonisolated(unsafe) private var fired: [String] = []

private struct Host<V: View>: View {
    @ViewBuilder let make: ([Int], Bool) -> V
    @SwiftOpenUI.State private var ids = [1, 2]
    @SwiftOpenUI.State private var banner = false
    init(@ViewBuilder make: @escaping ([Int], Bool) -> V) { self.make = make }
    var body: some View {
        if setIDs == nil { (setIDs, setBanner) = ($ids, $banner) }
        return make(ids, banner)
    }
}

private struct Cell: View {
    let id: Int
    @SwiftOpenUI.State private var number = 0
    var body: some View {
        if states[id] == nil { states[id] = $number }
        return Text("c\(id)=\(number)").onChange(of: id) { old, new in fired.append("\(old)>\(new)") }
    }
}
