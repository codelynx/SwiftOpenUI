import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A stack lays out every view of the lists in it, however the lists are
/// nested or styled: `HStack { ForEach(items) { a; b } }` puts them all side
/// by side, as if written out.
final class GTK4NestedListStackTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: - Layout

    func testListsInsideLists() throws {
        try assertLaidOutAs(["a1", "b1", "a2", "b2"], "two views per element") {
            ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") }
        }
        try assertLaidOutAs(["a", "b1", "c", "b2"], "an if in a ForEach") {
            Text("a"); ForEach([1, 2], id: \.self) { i in Text("b\(i)"); if i == 1 { Text("c") } }
        }
        try assertLaidOutAs(["13", "14", "23", "24"], "a ForEach in a ForEach") {
            ForEach([1, 2], id: \.self) { i in ForEach([3, 4], id: \.self) { Text("\(i)\($0)") } }
        }
        try assertLaidOutAs(["a", "b"], "nothing for a false if") {
            ForEach([1, 2, 3], id: \.self) { i in if i == 1 { Text("a") } else if i == 3 { Text("b") } }
        }
        try assertLaidOutAs(["a1", "b1", "a2", "b2"], "a GridRow per element") {
            ForEach([1, 2], id: \.self) { i in GridRow { Text("a\(i)"); Text("b\(i)") } }
        }
    }

    func testStyledLists() throws {
        try assertLaidOutAs(["a", "b", "c"], "a color") {
            Group { Text("a"); Text("b") }.foregroundColor(.red); Text("c")
        }
        try assertLaidOutAs(["a", "b"], "the only child, two styles") {
            Group { Text("a"); Text("b") }.fontWeight(.regular).foregroundColor(.red)
        }
        try assertLaidOutAs(["a1", "b1", "a2", "b2"], "a nested list") {
            ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") }.foregroundColor(.red)
        }
        try assertLaidOutAs(["a", "b"], "a style under a modifier") {
            Group { Text("a"); Text("b") }.foregroundColor(.red).opacity(0.5)
        }
    }

    /// A modified or styled view in an `if`: `as?` sees the modifier through
    /// the `if`'s Optional, which made rendering it recurse without end.
    func testModifiedViewInAnIf() throws {
        try assertLaidOutAs(["0", "2"], "a style") {
            ForEach(0..<3) { i in if i != 1 { Text("\(i)").foregroundColor(.red) } }
        }
        try assertLaidOutAs(["0", "2"], "a modifier") {
            ForEach(0..<3) { i in if i != 1 { Text("\(i)").opacity(0.5) } }
        }
        try assertLaidOutAs(["a", "b"], "a modified list") {
            ForEach(0..<2) { i in if i == 1 { Group { Text("a"); Text("b") }.foregroundColor(.red).opacity(0.5) } }
        }
        let window = try show(Grid {
            ForEach(0..<3) { i in if i != 1 { GridRow { Text("a\(i)"); Text("b\(i)") }.padding(2) } }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        let found = labels(in: window)
        XCTAssertEqual(found.keys.sorted(), ["a0", "a2", "b0", "b2"])
        XCTAssertEqual(try XCTUnwrap(found["a0"]).y, try XCTUnwrap(found["b0"]).y, accuracy: 1)
    }

    /// The same on its own, not in a container.
    func testModifiedViewInAnIfOnItsOwn() throws {
        let window = try show(ForEach(0..<3) { i in if i != 1 { Text("\(i)").padding(2) } })
        defer { gtk_window_destroy(windowPointer(window)) }
        XCTAssertEqual(labels(in: window).keys.sorted(), ["0", "2"])
    }

    /// Each view gets the style and the modifier of the lists around it.
    func testStyleReachesEachView() {
        let color = gtkDescribeView(Text("a").foregroundColor(.red))
        let stack = gtkDescribeView(HStack { ForEach([1, 2], id: \.self) { _ in Text("a"); Text("a") }.foregroundColor(.red) })
        XCTAssertEqual(stack.children.map(\.kind), Array(repeating: .foregroundColor, count: 4))
        XCTAssertEqual(stack.children.map(\.props), Array(repeating: color.props, count: 4))
        let bordered = gtkDescribeView(VStack { ForEach([1, 2], id: \.self) { _ in Text("a"); Text("a") }.border(.red) })
        XCTAssertEqual(bordered.children.map(\.kind), Array(repeating: .border, count: 4))
    }

    /// A Spacer from a list pushes the views around it apart, along the stack.
    func testSpacerInANestedList() throws {
        let window = try show(HStack { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); if i == 1 { Spacer() } } }
            .frame(width: 300))
        defer { gtk_window_destroy(windowPointer(window)) }
        let found = labels(in: window)
        XCTAssertGreaterThan(try XCTUnwrap(found["a2"]).x - XCTUnwrap(found["a1"]).x, 200)
    }

    /// A real container in a list, and a styled one, is still one child.
    func testContainersInListsStayWhole() throws {
        let window = try show(HStack {
            ForEach([1, 2], id: \.self) { i in VStack { Text("a\(i)"); Text("b\(i)") }.foregroundColor(.red) }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        let found = labels(in: window)
        let a = try XCTUnwrap(found["a1"]), b = try XCTUnwrap(found["b1"]), a2 = try XCTUnwrap(found["a2"])
        XCTAssertEqual(a.x, b.x, accuracy: 3)
        XCTAssertGreaterThan(b.y, a.y + 8)
        XCTAssertEqual(a.y, a2.y, accuracy: 1)
    }

    // MARK: - Updates

    /// A stack's views keep their state when elements come, go or move, and
    /// new values show whether they are updated in place or rebuilt.
    func testRebuilds() throws {
        try assertRebuilds { ids, version in HStack { Rows(ids: ids, version: version).rows } }
        try assertRebuilds { ids, version in VStack { Rows(ids: ids, version: version).rows } }
        try assertRebuilds { ids, version in HStack { Rows(ids: ids, version: version).rows.foregroundColor(.red) } }
        try assertRebuilds { ids, version in Rows(ids: ids, version: version).rows }
    }

    private func assertRebuilds<V: View>(line: UInt = #line, _ make: @escaping ([Int], Int) -> V) throws {
        (setIDs, setVersion, states) = (nil, nil, [:])
        let window = try show(Host(make: make))
        defer { gtk_window_destroy(windowPointer(window)) }
        for id in [1, 2] { try XCTUnwrap(states[id], line: line).wrappedValue = id * 10 }
        spin()
        func expect(_ ids: [Int], _ version: Int, _ what: String) {
            let expected = ids.flatMap { ["t\($0) v\(version)", "c\($0)=\($0 * 10)"] }
            XCTAssertEqual(Set(labels(in: window).keys), Set(expected), what, line: line)
        }
        expect([1, 2], 0, "before")
        setVersion?.wrappedValue = 1; spin(); expect([1, 2], 1, "new value")
        setIDs?.wrappedValue = [2, 1]; spin(); expect([2, 1], 1, "reorder")
        setIDs?.wrappedValue = [0, 2, 1]; spin(); expect([0, 2, 1], 1, "insert")
        setIDs?.wrappedValue = [2]; spin(); expect([2], 1, "remove")
        setVersion?.wrappedValue = 2; spin(); expect([2], 2, "new value after")
    }

    // MARK: - Helpers

    /// `content` is laid out in each stack as `texts` written out are.
    private func assertLaidOutAs<V: View>(
        _ texts: [String], _ name: String, line: UInt = #line, @ViewBuilder _ content: () -> V
    ) throws {
        let content = content()
        func compare<A: View, B: View>(_ stack: String, _ actual: A, _ expected: B) throws {
            let window = try show(actual), reference = try show(expected)
            defer { for w in [window, reference] { gtk_window_destroy(windowPointer(w)) } }
            let found = labels(in: window), wanted = labels(in: reference)
            XCTAssertEqual(found.keys.sorted(), wanted.keys.sorted(), "\(name), \(stack)", line: line)
            for (text, place) in wanted {
                guard let at = found[text] else { continue }
                XCTAssertEqual(at.x, place.x, accuracy: 0.6, "\(name), \(stack): \(text) x", line: line)
                XCTAssertEqual(at.y, place.y, accuracy: 0.6, "\(name), \(stack): \(text) y", line: line)
            }
        }
        // One ForEach of single views was already laid out right.
        let written = ForEach(texts, id: \.self) { Text($0) }
        try compare("HStack", HStack { content }, HStack { written })
        try compare("VStack", VStack(alignment: .leading) { content }, VStack(alignment: .leading) { written })
        try compare("ZStack", ZStack { content }, ZStack { written })
        // A Spacer picks the stacks' other layout.
        try compare("HStack with a Spacer", HStack { content; Spacer() }, HStack { written; Spacer() })
    }

    private func show<V: View>(_ view: V) throws -> UnsafeMutablePointer<GtkWidget> {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        spin()
        return window
    }

    /// Every label by its text, with its center in the window.
    private func labels(in window: UnsafeMutablePointer<GtkWidget>) -> [String: (x: Double, y: Double)] {
        var found: [String: (x: Double, y: Double)] = [:]
        func walk(_ widget: UnsafeMutablePointer<GtkWidget>) {
            if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
                var bounds = graphene_rect_t()
                XCTAssertNotEqual(gtk_widget_compute_bounds(widget, window, &bounds), 0)
                XCTAssertNil(found[String(cString: text)], "shown twice")
                found[String(cString: text)] = (Double(bounds.origin.x + bounds.size.width / 2),
                                                Double(bounds.origin.y + bounds.size.height / 2))
            }
            var child = gtk_widget_get_first_child(widget)
            while let c = child { walk(c); child = gtk_widget_get_next_sibling(c) }
        }
        if let child = gtk_window_get_child(windowPointer(window)) { walk(child) }
        return found
    }

    private func spin() {
        let end = Date().addingTimeInterval(0.06)
        while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    }
}

nonisolated(unsafe) private var setIDs: Binding<[Int]>?
nonisolated(unsafe) private var setVersion: Binding<Int>?
nonisolated(unsafe) private var states: [Int: Binding<Int>] = [:]

private struct Rows {
    let ids: [Int]
    let version: Int
    @ViewBuilder var rows: some View {
        ForEach(ids, id: \.self) { id in Text("t\(id) v\(version)"); Cell(id: id) }
    }
}

private struct Host<V: View>: View {
    let make: ([Int], Int) -> V
    @SwiftOpenUI.State private var ids = [1, 2]
    @SwiftOpenUI.State private var version = 0
    init(make: @escaping ([Int], Int) -> V) { self.make = make }
    var body: some View {
        if setIDs == nil { (setIDs, setVersion) = ($ids, $version) }
        return make(ids, version)
    }
}

private struct Cell: View {
    let id: Int
    @SwiftOpenUI.State private var number = 0
    var body: some View {
        if states[id] == nil { states[id] = $number }
        return Text("c\(id)=\(number)")
    }
}
