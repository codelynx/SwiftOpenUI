#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A container's content splits into separate children only when it's list
/// content (`stackElements(of:)`): a block, `ForEach`, `Group`, a
/// conditional, or a modifier over one. A real stack is one child, laid out
/// by itself: `VStack { HStack { a; b } }` puts `a` and `b` side by side
/// (#311).
final class GTK4SingleStackChildTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    // MARK: Layout

    func testHStackInAVStackIsSideBySide() throws {
        let o = try origins(VStack { HStack { Text("AAA"); Text("BBB") } })
        try assertSideBySide(o)
    }

    func testVStackInAnHStackIsStacked() throws {
        let o = try origins(HStack { VStack { Text("AAA"); Text("BBB") } })
        try assertStacked(o)
    }

    func testHStackInAGroupInAVStackIsSideBySide() throws {
        let o = try origins(VStack { Group { HStack { Text("AAA"); Text("BBB") } } })
        try assertSideBySide(o)
    }

    func testModifiedHStackInAVStackIsSideBySide() throws {
        let o = try origins(VStack { HStack { Text("AAA"); Text("BBB") }.padding(4) })
        try assertSideBySide(o)
    }

    func testHStackInAFormIsSideBySide() throws {
        let o = try origins(Form { HStack { Text("AAA"); Text("BBB") } })
        try assertSideBySide(o)
    }

    // List content still splices into the stack.

    func testBlockInAnHStackIsSideBySide() throws {
        try assertSideBySide(try origins(HStack { Text("AAA"); Text("BBB") }))
    }

    func testGroupInAnHStackIsSideBySide() throws {
        try assertSideBySide(try origins(HStack { Group { Text("AAA"); Text("BBB") } }))
    }

    func testForEachInAnHStackIsSideBySide() throws {
        try assertSideBySide(try origins(HStack { ForEach(["AAA", "BBB"], id: \.self) { Text($0) } }))
    }

    func testModifiedForEachInAnHStackIsSideBySide() throws {
        try assertSideBySide(try origins(HStack {
            ForEach(["AAA", "BBB"], id: \.self) { Text($0) }.padding(2)
        }))
    }

    func testLooseGridRowInAVStackGivesItsCells() throws {
        try assertStacked(try origins(VStack { GridRow { Text("AAA"); Text("BBB") } }))
    }

    // MARK: Descriptors

    func testHStackInAVStackDescribesAsOneChild() {
        let node = gtkDescribeView(VStack { HStack { Text("AAA"); Text("BBB") } })
        XCTAssertEqual(node.kind, .vStack)
        XCTAssertEqual(node.children.map(\.kind), [.hStack])
        XCTAssertEqual(node.children.first?.children.map(\.kind), [.text, .text])
    }

    func testVStackInAnHStackDescribesAsOneChild() {
        let node = gtkDescribeView(HStack { VStack { Text("AAA"); Text("BBB") } })
        XCTAssertEqual(node.kind, .hStack)
        XCTAssertEqual(node.children.map(\.kind), [.vStack])
        XCTAssertEqual(node.children.first?.children.map(\.kind), [.text, .text])
    }

    func testListContentStillDescribesAsElements() {
        XCTAssertEqual(gtkDescribeView(HStack { Text("AAA"); Text("BBB") }).children.map(\.kind),
                       [.text, .text])
        XCTAssertEqual(gtkDescribeView(HStack {
            ForEach(["AAA", "BBB"], id: \.self) { Text($0) }.padding(2)
        }).children.map(\.kind), [.padding, .padding])
    }

    /// The descriptor tree matches the widgets: as many stack children
    /// described as rendered.
    func testDescribedChildrenMatchRenderedWidgets() throws {
        let view = VStack { HStack { Text("AAA"); Text("BBB") } }
        let root = try render(view)
        defer { g_object_unref(gpointer(root)) }
        var count = 0
        var child = gtk_widget_get_first_child(root)
        while let c = child { count += 1; child = gtk_widget_get_next_sibling(c) }
        XCTAssertEqual(count, gtkDescribeView(view).children.count)
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

/// Renders `view` at its natural size; each label's origin, by its text.
private func origins<V: View>(_ view: V) throws -> [String: (x: Double, y: Double)] {
    let root = try render(view)
    defer { g_object_unref(gpointer(root)) }
    var width: gint = 0, height: gint = 0
    gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
    gtk_widget_measure(root, GTK_ORIENTATION_VERTICAL, width, nil, &height, nil, nil)
    gtk_widget_allocate(root, width, height, -1, nil)
    var result: [String: (x: Double, y: Double)] = [:]
    func walk(_ widget: Widget) {
        if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
            var zero = graphene_point_t(), origin = graphene_point_t()
            _ = gtk_widget_compute_point(widget, root, &zero, &origin)
            result[String(cString: text)] = (Double(origin.x), Double(origin.y))
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child { walk(c); child = gtk_widget_get_next_sibling(c) }
    }
    walk(root)
    return result
}

private func assertSideBySide(_ o: [String: (x: Double, y: Double)],
                              file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try XCTUnwrap(o["AAA"], file: file, line: line)
    let b = try XCTUnwrap(o["BBB"], file: file, line: line)
    XCTAssertEqual(a.y, b.y, "AAA and BBB should share a row", file: file, line: line)
    XCTAssertGreaterThan(b.x, a.x, "BBB should be right of AAA", file: file, line: line)
}

private func assertStacked(_ o: [String: (x: Double, y: Double)],
                           file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try XCTUnwrap(o["AAA"], file: file, line: line)
    let b = try XCTUnwrap(o["BBB"], file: file, line: line)
    // Centered, so "AAA" and "BBB" may differ by their glyphs' width.
    XCTAssertEqual(a.x, b.x, accuracy: 3, "AAA and BBB should share a column", file: file, line: line)
    XCTAssertGreaterThan(b.y, a.y, "BBB should be below AAA", file: file, line: line)
}
#endif
