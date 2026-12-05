import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #175 on GTK4: a DisclosureGroup without a binding, and an OutlineGroup's
/// rows, collapsed on every full rebuild of their host. Expansion is now
/// kept in the host lifecycle's RestorableStateStore by view identity
/// (OutlineGroup nodes by ancestor-ID path). Real mapped window, main loop
/// pumped; expanders are toggled through the real GTK widgets.
final class GTK4DisclosureStateTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: - Probe D (from probe/gtk4-onappear-expansion, 49d5715)

    /// D (text-only): the counter changes only a Text.
    func testD_ExpansionSurvivesTextOnlyChange() throws {
        try checkExpansion(ExpansionView(probe: Probe(), structural: false), label: "D text-only")
    }

    /// D (structural): the counter also changes the row count.
    func testD_ExpansionSurvivesFullRebuild() throws {
        try checkExpansion(ExpansionView(probe: Probe(), structural: true), label: "D full-rebuild")
    }

    private func checkExpansion(_ view: ExpansionView, label: String) throws {
        let (window, root) = try presented(view, height: 500)
        defer { close(window) }
        let held = try heldLabel(root, text: "count 0")
        defer { g_object_unref(gpointer(held)) }

        try setExpander("G", expanded: true, in: root)
        let row = try XCTUnwrap(treeRow(in: root, at: 0), "no tree row for \"a\"")
        gtk_tree_list_row_set_expanded(row, 1)
        g_object_unref(gpointer(row))
        spin()
        let groupBefore = isExpanderExpanded("G", in: root)
        let a1Before = labelTexts(in: root).contains("a1")

        view.probe.count.wrappedValue = 1
        spin()
        let path = inWindow(held) ? "narrow" : "full-rebuild"
        let groupAfter = isExpanderExpanded("G", in: root)
        let a1After = labelTexts(in: root).contains("a1")
        print("PROBE \(label): before[G=\(groupBefore) a1Shown=\(a1Before)] after[G=\(groupAfter) a1Shown=\(a1After)] countUpdated=\(labelTexts(in: root).contains("count 1")) path=\(path)")

        XCTAssertTrue(groupBefore && a1Before, "setup didn't expand both")
        XCTAssertTrue(labelTexts(in: root).contains("count 1"), "the counter didn't update")
        XCTAssertTrue(groupAfter, "DisclosureGroup \"G\" collapsed on the update")
        XCTAssertTrue(a1After, "OutlineGroup row \"a\" collapsed on the update")
    }

    // MARK: - The cases from Win32DisclosureStateTests (#186)

    func testExpansionSurvivesRebuilds() throws {
        let probe = Probe()
        let (window, root) = try presented(Groups(probe: probe))
        defer { close(window) }
        XCTAssertFalse(labelTexts(in: root).contains("inside A"))
        try setExpander("A", expanded: true, in: root)
        probe.count.wrappedValue = 1
        spin()
        probe.count.wrappedValue = 2
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("count 2"))
        XCTAssertTrue(labelTexts(in: root).contains("inside A"), "expansion lost on rebuild: \(labelTexts(in: root))")
    }

    /// `isExpanded: true` without a binding is the starting state; the user
    /// can still collapse it, and that sticks.
    func testInitialExpandedCanCollapse() throws {
        let probe = Probe()
        let (window, root) = try presented(Groups(probe: probe))
        defer { close(window) }
        XCTAssertTrue(labelTexts(in: root).contains("inside B"))
        try setExpander("B", expanded: false, in: root)
        probe.count.wrappedValue = 1
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("count 1"))
        XCTAssertFalse(labelTexts(in: root).contains("inside B"))
    }

    /// Hidden and shown again, the group starts fresh, as in SwiftUI.
    func testHiddenGroupForgetsExpansion() throws {
        let probe = Probe()
        let (window, root) = try presented(Groups(probe: probe))
        defer { close(window) }
        try setExpander("A", expanded: true, in: root)
        probe.show.wrappedValue = false
        spin()
        probe.show.wrappedValue = true
        spin()
        XCTAssertNotNil(expander("A", in: root))
        XCTAssertFalse(labelTexts(in: root).contains("inside A"))
    }

    /// A group inside a stateful child keeps its expansion when the parent
    /// rebuilds and recreates the child's host.
    func testExpansionSurvivesParentRebuild() throws {
        let probe = Probe()
        let (window, root) = try presented(ParentOfGroup(probe: probe))
        defer { close(window) }
        try setExpander("C", expanded: true, in: root)
        XCTAssertTrue(labelTexts(in: root).contains("inside C 0"))
        probe.count.wrappedValue = 1
        spin()
        XCTAssertTrue(labelTexts(in: root).contains("parent 1"))
        XCTAssertTrue(labelTexts(in: root).contains("inside C 0"), "\(labelTexts(in: root))")
    }

    /// A group with a binding is the app's: a rebuild shows the binding.
    func testBoundGroupFollowsItsBinding() throws {
        let probe = Probe()
        let (window, root) = try presented(BoundGroup(probe: probe))
        defer { close(window) }
        try setExpander("D", expanded: true, in: root)
        XCTAssertEqual(probe.expanded.wrappedValue, true)
        probe.expanded.wrappedValue = false
        spin()
        XCTAssertFalse(isExpanderExpanded("D", in: root))
    }

    // MARK: - OutlineGroup

    /// Expand a → a1 (so a1x shows), rebuild: all stay expanded. Then
    /// remove a1 from the data: nothing breaks, a stays expanded; a1 put
    /// back starts collapsed (its stored key was dropped).
    func testNestedOutlineExpansionSurvivesAndToleratesRemoval() throws {
        let probe = Probe()
        let (window, root) = try presented(NestedOutline(probe: probe), height: 500)
        defer { close(window) }
        try expandTreeRow("a", in: root)
        try expandTreeRow("a1", in: root)
        XCTAssertTrue(labelTexts(in: root).contains("a1x"))

        probe.count.wrappedValue = 1
        spin()
        probe.count.wrappedValue = 2
        spin()
        let texts = labelTexts(in: root)
        XCTAssertTrue(texts.contains("rows 2"))
        XCTAssertTrue(texts.contains("a1x"), "nested expansion lost: \(texts)")
        XCTAssertTrue(texts.contains("a2"))

        probe.dropA1.wrappedValue = true
        spin()
        let afterRemoval = labelTexts(in: root)
        XCTAssertFalse(afterRemoval.contains("a1"))
        XCTAssertTrue(afterRemoval.contains("a2"), "a collapsed when a child went away: \(afterRemoval)")

        probe.dropA1.wrappedValue = false
        spin()
        let readded = labelTexts(in: root)
        XCTAssertTrue(readded.contains("a1"))
        XCTAssertFalse(readded.contains("a1x"), "a removed node's expansion came back: \(readded)")
    }

    /// Collapsing a parent forgets its descendants' expansion, as
    /// GtkTreeListModel does.
    func testCollapsingAParentForgetsDescendants() throws {
        let probe = Probe()
        let (window, root) = try presented(NestedOutline(probe: probe), height: 500)
        defer { close(window) }
        try expandTreeRow("a", in: root)
        try expandTreeRow("a1", in: root)
        try collapseTreeRow("a", in: root)
        try expandTreeRow("a", in: root)
        XCTAssertFalse(labelTexts(in: root).contains("a1x"))
        probe.count.wrappedValue = 1
        spin()
        let texts = labelTexts(in: root)
        XCTAssertTrue(texts.contains("a1"))
        XCTAssertFalse(texts.contains("a1x"), "\(texts)")
    }
}

// MARK: - Fixtures

private final class Probe {
    var count: Binding<Int>!
    var show: Binding<Bool>!
    var expanded: Binding<Bool>!
    var dropA1: Binding<Bool>!
}

private struct Node: Identifiable {
    let id: String
    let children: [Node]?
}

private let probeTree = [
    Node(id: "a", children: [Node(id: "a1", children: nil)]),
    Node(id: "b", children: nil),
]

private struct ExpansionView: View {
    let probe: Probe
    let structural: Bool
    @SwiftOpenUI.State var n = 0
    var body: some View {
        if probe.count == nil { probe.count = $n }
        return VStack {
            Text("count \(n)")
            if structural {
                ForEach(0..<n, id: \.self) { i in Text("row \(i)") }
            }
            DisclosureGroup("G") { Text("inside") }
            OutlineGroup(probeTree, id: \.id, children: \.children) { node in
                Text(node.id)
            }
        }
    }
}

private struct Groups: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var show = true
    var body: some View {
        if probe.count == nil { probe.count = $count; probe.show = $show }
        return VStack {
            Text("count \(count)")
            if show {
                DisclosureGroup("A") { Text("inside A") }
            }
            DisclosureGroup("B", isExpanded: true) { Text("inside B") }
        }
    }
}

private struct ChildGroup: View {
    @SwiftOpenUI.State var local = 0
    var body: some View {
        DisclosureGroup("C") { Text("inside C \(local)") }
    }
}

private struct ParentOfGroup: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    var body: some View {
        if probe.count == nil { probe.count = $count }
        return VStack {
            Text("parent \(count)")
            ChildGroup()
        }
    }
}

private struct BoundGroup: View {
    let probe: Probe
    @SwiftOpenUI.State var expanded = false
    var body: some View {
        if probe.expanded == nil { probe.expanded = $expanded }
        return DisclosureGroup("D", isExpanded: $expanded) { Text("inside D") }
    }
}

/// a → (a1 → a1x, a2), b. `count` also changes the row count, so every
/// change is a full rebuild.
private struct NestedOutline: View {
    let probe: Probe
    @SwiftOpenUI.State var count = 0
    @SwiftOpenUI.State var dropA1 = false
    var body: some View {
        if probe.count == nil { probe.count = $count; probe.dropA1 = $dropA1 }
        let a1 = Node(id: "a1", children: [Node(id: "a1x", children: nil)])
        let a2 = Node(id: "a2", children: nil)
        let tree = [
            Node(id: "a", children: dropA1 ? [a2] : [a1, a2]),
            Node(id: "b", children: nil),
        ]
        return VStack {
            Text("rows \(count)")
            ForEach(0..<count, id: \.self) { i in Text("extra \(i)") }
            OutlineGroup(tree, id: \.id, children: \.children) { node in
                Text(node.id)
            }
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func presented<V: View>(_ view: V, height: Int32 = 300) throws -> (Widget, Widget) {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, height)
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
    for _ in 0..<100 { _ = g_main_context_iteration(nil, 0) }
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

private func labelTexts(in widget: Widget) -> [String] {
    var texts: [String] = []
    walk(widget) { w in
        if gtk_widget_get_mapped(w) != 0, let text = labelText(w) { texts.append(text) }
    }
    return texts
}

private func heldLabel(_ root: Widget, text: String) throws -> Widget {
    var found: Widget?
    walk(root) { w in if found == nil, labelText(w) == text { found = w } }
    let label = try XCTUnwrap(found, "no label \"\(text)\"")
    g_object_ref(gpointer(label))
    return label
}

private func inWindow(_ widget: Widget) -> Bool {
    gtk_widget_get_root(widget) != nil
}

/// The GtkExpander titled `title` (its own label, not its content's).
private func expander(_ title: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in
        guard found == nil, typeName(w) == "GtkExpander" else { return }
        // The title label sits in the expander's header, its first child.
        if let header = gtk_widget_get_first_child(w) {
            walk(header) { h in if labelText(h) == title { found = w } }
        }
    }
    return found
}

private func setExpander(_ title: String, expanded: Bool, in root: Widget) throws {
    let target = try XCTUnwrap(expander(title, in: root), "no expander \(title)")
    gtk_swift_expander_set_expanded(target, expanded ? 1 : 0)
    spin()
}

private func isExpanderExpanded(_ title: String, in root: Widget) -> Bool {
    guard let target = expander(title, in: root) else { return false }
    return gtk_swift_expander_get_expanded(target) != 0
}

/// The GtkTreeListRow at `position` of the first GtkListView; caller unrefs.
private func treeRow(in root: Widget, at position: UInt32) -> OpaquePointer? {
    var listView: Widget?
    walk(root) { w in if listView == nil, typeName(w) == "GtkListView" { listView = w } }
    guard let listView,
          let model = gtk_list_view_get_model(OpaquePointer(listView)),
          let item = g_list_model_get_item(model, position) else { return nil }
    return OpaquePointer(item)
}

/// The tree row whose bound row widget shows `text`, found through the
/// GtkTreeExpander bound to it.
private func treeRow(showing text: String, in root: Widget) -> OpaquePointer? {
    var found: OpaquePointer?
    walk(root) { w in
        guard found == nil, typeName(w) == "GtkTreeExpander" else { return }
        var matches = false
        walk(w) { d in if labelText(d) == text { matches = true } }
        if matches, let row = gtk_tree_expander_get_list_row(OpaquePointer(w)) {
            found = row
        }
    }
    return found
}

private func expandTreeRow(_ text: String, in root: Widget) throws {
    let row = try XCTUnwrap(treeRow(showing: text, in: root), "no tree row \(text)")
    gtk_tree_list_row_set_expanded(row, 1)
    spin()
}

private func collapseTreeRow(_ text: String, in root: Widget) throws {
    let row = try XCTUnwrap(treeRow(showing: text, in: root), "no tree row \(text)")
    gtk_tree_list_row_set_expanded(row, 0)
    spin()
}
