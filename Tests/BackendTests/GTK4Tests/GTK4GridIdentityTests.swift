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
