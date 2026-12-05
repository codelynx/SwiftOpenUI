import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A nested stateful child in the shape that caused the librano runaway
/// `.task` loop: a child view whose `@State` guard must survive its
/// PARENT host's rebuild. Without child-state reconciliation, every parent
/// rebuild constructed a fresh `StateStorage` (guard reset), so guarded
/// once-only work re-fired on every rebuild. Since RFC #37 step 3 the state
/// is kept by view identity (ChildStateSlot), not by render position.
private struct GuardedChild: View {
    @State private var hasStarted = false
    var body: some View {
        ChildProbe.guarded = $hasStarted
        return Text(hasStarted ? "started" : "idle")
    }
}

/// Same-typed stateful siblings.
private struct TaggedChild: View {
    let tag: String
    @State private var value = 0
    var body: some View {
        ChildProbe.tagged[tag] = $value
        return Text("\(tag):\(value)")
    }
}

/// The latest rendered child's bindings, by child.
private enum ChildProbe {
    nonisolated(unsafe) static var guarded: Binding<Bool>?
    nonisolated(unsafe) static var tagged: [String: Binding<Int>] = [:]
    static func reset() { guarded = nil; tagged = [:] }
}

final class GTK4ChildStateReconciliationTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    override func setUp() {
        super.setUp()
        ChildProbe.reset()
    }

    /// Regression test for the runaway-`.task` bug: a nested stateful
    /// child's @State must survive a full rebuild of its parent host.
    func testNestedChildStateSurvivesParentRebuild() throws {
        try requireGTK()

        let host = GTKViewHost(buildBody: {
            gtkRenderView(GuardedChild())
        })

        // Initial build — mirrors gtkRenderStatefulView's ritual.
        let previousHost = GTKViewHost.getCurrentRebuilding()
        GTKViewHost.setCurrentRebuilding(host)
        let widget = host.buildBodyWithTracking()
        GTKViewHost.setCurrentRebuilding(previousHost)
        gtk_box_append(boxPointer(host.container), widgetFromOpaque(widget))

        XCTAssertEqual(labelTexts(in: host.container), ["idle"])

        // Simulate the guarded work's first firing (task sets its flag) …
        try XCTUnwrap(ChildProbe.guarded).wrappedValue = true

        // … then a full parent rebuild (what reset the guard pre-fix).
        host.rebuild()

        // The freshly constructed child must have the restored value: the
        // guard stays latched, and the rendered output reflects it.
        XCTAssertEqual(ChildProbe.guarded?.wrappedValue, true, "child @State was reset by parent rebuild")
        XCTAssertEqual(labelTexts(in: host.container), ["started"])
    }

    /// Keyed rows keep their own state when reordered: identity includes
    /// the ForEach element id, so state follows the row, not the position.
    /// (Before RFC #37 step 3 it stayed at the position: "B:7", "A:0".)
    func testSameTypedKeyedSiblingReorderKeepsStateWithItsRow() throws {
        try requireGTK()

        var swapped = false
        let host = GTKViewHost(buildBody: {
            let tags = swapped ? ["B", "A"] : ["A", "B"]
            return gtkRenderView(VStack {
                ForEach(tags, id: \.self) { tag in TaggedChild(tag: tag) }
            })
        })

        let previousHost = GTKViewHost.getCurrentRebuilding()
        GTKViewHost.setCurrentRebuilding(host)
        let widget = host.buildBodyWithTracking()
        GTKViewHost.setCurrentRebuilding(previousHost)
        gtk_box_append(boxPointer(host.container), widgetFromOpaque(widget))

        XCTAssertEqual(labelTexts(in: host.container), ["A:0", "B:0"])

        // Give row "A" a distinctive value.
        try XCTUnwrap(ChildProbe.tagged["A"]).wrappedValue = 7

        // Swap the rows and rebuild the parent.
        swapped = true
        host.rebuild()

        XCTAssertEqual(
            labelTexts(in: host.container), ["B:0", "A:7"],
            "state is keyed by identity; a keyed reorder keeps it with its row")
    }

    /// Mismatched type at the same position must fail open (no restore,
    /// no crash): the identity includes the type.
    func testTypeChangeAtSamePositionSkipsRestore() throws {
        try requireGTK()

        var useGuarded = true
        let host = GTKViewHost(buildBody: {
            useGuarded
                ? gtkRenderView(GuardedChild())
                : gtkRenderView(TaggedChild(tag: "T"))
        })

        let previousHost = GTKViewHost.getCurrentRebuilding()
        GTKViewHost.setCurrentRebuilding(host)
        let widget = host.buildBodyWithTracking()
        GTKViewHost.setCurrentRebuilding(previousHost)
        gtk_box_append(boxPointer(host.container), widgetFromOpaque(widget))

        try XCTUnwrap(ChildProbe.guarded).wrappedValue = true

        useGuarded = false
        host.rebuild()

        // Different type at position 0 → fresh default state, no crash.
        XCTAssertEqual(labelTexts(in: host.container), ["T:0"])
        XCTAssertEqual(ChildProbe.tagged["T"]?.wrappedValue, 0)
    }
}

// MARK: - Helpers

private func requireGTK(
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.", file: file, line: line)
    }
}

private func widgetTypeName(_ widget: UnsafeMutablePointer<GtkWidget>) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

/// Collect all GtkLabel texts under a widget in DFS order.
private func labelTexts(in widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
    var result: [String] = []
    labelTextsWalk(in: widget, result: &result)
    return result
}

private func labelTextsWalk(in widget: UnsafeMutablePointer<GtkWidget>, result: inout [String]) {
    if widgetTypeName(widget) == "GtkLabel" {
        result.append(String(cString: gtk_label_get_text(OpaquePointer(widget))))
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        labelTextsWalk(in: c, result: &result)
        child = gtk_widget_get_next_sibling(c)
    }
}
