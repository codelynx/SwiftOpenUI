import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// PR #228 review: what a view in a lazy row keeps across a parent rebuild
/// through its host's pass, or the row's own, still holds: a
/// DisclosureGroup's expansion (#175), in a LazyVStack row. Real mapped
/// window.
final class GTK4LazyRowHostContextTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    /// In a stateful row, the expansion is kept by the row's host's pass.
    func testDisclosureGroupExpansionInStatefulRowSurvivesParentRebuild() throws {
        try assertExpansionKept(stateful: true)
    }

    /// In a row with no @State, by the row's own pass (new with #218).
    func testDisclosureGroupExpansionInStatelessRowSurvivesParentRebuild() throws {
        try assertExpansionKept(stateful: false)
    }

    private func assertExpansionKept(stateful: Bool, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(DisclosureRows(probe: probe, stateful: stateful))
        defer { close(window) }
        let target = try XCTUnwrap(expander("group 1", in: root), "no expander", line: line)
        XCTAssertEqual(gtk_swift_expander_get_expanded(target), 0, line: line)
        gtk_swift_expander_set_expanded(target, 1)
        spin()
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 1"), "no structural rebuild", line: line)
        let after = try XCTUnwrap(expander("group 1", in: root), "no expander after", line: line)
        XCTAssertNotEqual(gtk_swift_expander_get_expanded(after), 0, "expansion lost", line: line)
        XCTAssertTrue(shownTexts(in: root).contains("details 1"), line: line)
        // The other groups stay as they were.
        XCTAssertEqual(gtk_swift_expander_get_expanded(try XCTUnwrap(expander("group 2", in: root))), 0, line: line)
    }

}

// MARK: - Fixtures

private final class Probe {
    var parent: Binding<Int>!
}

private struct StatefulGroupRow: View {
    let n: Int
    @SwiftOpenUI.State var taps = 0
    var body: some View {
        DisclosureGroup("group \(n)") { Text("details \(n)") }
    }
}

private struct StatelessGroupRow: View {
    let n: Int
    var body: some View {
        DisclosureGroup("group \(n)") { Text("details \(n)") }
    }
}

private struct DisclosureRows: View {
    let probe: Probe
    let stateful: Bool
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.parent == nil { probe.parent = $count }
        return VStack {
            ForEach(0..<count, id: \.self) { Text("rebuild \($0 + 1)") }
            LazyVStack(Array(0..<50)) { n in row(n) }
        }
    }

    @SwiftOpenUI.ViewBuilder
    private func row(_ n: Int) -> some View {
        if stateful {
            StatefulGroupRow(n: n)
        } else {
            StatelessGroupRow(n: n)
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

private func labelText(_ widget: Widget) -> String? {
    guard gtk_swift_is_label(widget) != 0, let t = gtk_label_get_text(OpaquePointer(widget)) else { return nil }
    return String(cString: t)
}

/// The GtkExpander titled `title` (its own label, not its content's).
private func expander(_ title: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in
        guard found == nil, typeName(w) == "GtkExpander" else { return }
        if let header = gtk_widget_get_first_child(w) {
            walk(header) { h in if labelText(h) == title { found = w } }
        }
    }
    return found
}

/// The text of every mapped label.
private func shownTexts(in root: Widget) -> [String] {
    var texts: [String] = []
    walk(root) { w in
        if gtk_widget_get_mapped(w) != 0, let text = labelText(w) { texts.append(text) }
    }
    return texts
}
