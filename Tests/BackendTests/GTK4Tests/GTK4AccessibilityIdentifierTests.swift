import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.accessibilityIdentifier` on GTK4: the identifier is the content
/// widget's accessible ID (its GtkBuildable ID; GTK 4.22+ also reports it as
/// the AT-SPI accessible ID), the way Win32 sets the AutomationId.
final class GTK4AccessibilityIdentifierTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private func requireGTK() throws {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
    }

    func testIdentifierIsSetOnTheContentWidget() throws {
        try requireGTK()
        let widget = widgetFromOpaque(gtkRenderView(
            Button("Save") {}.accessibilityIdentifier("save-button")
        ))
        XCTAssertEqual(gtkAccessibilityIdentifier(of: widget), "save-button")
        XCTAssertTrue(gtkWidgetTypeName(widget).contains("Button"),
                      "the identifier should be on the button itself, not a wrapper: \(gtkWidgetTypeName(widget))")
    }

    /// GTK 4.22+ reports the identifier as the accessible ID, which AT-SPI
    /// test tools read. Older GTK has no accessible ID to check.
    func testAccessibleIdMatchesOnGTK422() throws {
        try requireGTK()
        let widget = widgetFromOpaque(gtkRenderView(
            Text("Total").accessibilityIdentifier("total-label")
        ))
        var buffer = [CChar](repeating: 0, count: 256)
        guard gtk_swift_accessible_copy_accessible_id(widget, &buffer, Int32(buffer.count)) == 1 else {
            throw XCTSkip("GTK older than 4.22 has no accessible ID")
        }
        XCTAssertEqual(String(cString: buffer), "total-label")
    }

    func testNoIdentifierWithoutTheModifier() throws {
        try requireGTK()
        let widget = widgetFromOpaque(gtkRenderView(Button("Plain") {}))
        XCTAssertNil(gtkAccessibilityIdentifier(of: widget))
    }

    /// Like Win32's AutomationId: both land on the same widget, and the
    /// outer modifier is applied last.
    func testOuterIdentifierWinsOnTheSameWidget() throws {
        try requireGTK()
        let widget = widgetFromOpaque(gtkRenderView(
            Text("x").accessibilityIdentifier("inner").accessibilityIdentifier("outer")
        ))
        XCTAssertEqual(gtkAccessibilityIdentifier(of: widget), "outer")
    }

    func testIdentifiersOnSiblingsStaySeparate() throws {
        try requireGTK()
        let root = widgetFromOpaque(gtkRenderView(
            VStack {
                Button("One") {}.accessibilityIdentifier("one")
                Button("Two") {}.accessibilityIdentifier("two")
            }
        ))
        XCTAssertEqual(identifiers(in: root).sorted(), ["one", "two"])
    }

    /// A changed identifier is in the descriptor tree, so the rebuild sets
    /// the new one instead of keeping the old widget.
    func testChangedIdentifierIsAppliedOnRebuild() throws {
        try requireGTK()
        let probe = IdentifierProbe()
        let (window, root) = try presented(IdentifierParent(probe: probe))
        defer { close(window) }
        XCTAssertEqual(identifiers(in: root), ["field-0"])
        probe.index?.wrappedValue = 1
        spin()
        XCTAssertEqual(identifiers(in: root), ["field-1"])
    }

    func testDescribeAccessibilityIdentifierProducesWidgetProperty() {
        let node = gtkDescribeView(Text("x").accessibilityIdentifier("id-x"))
        XCTAssertEqual(node.kind, .widgetProperty)
        guard case let .widgetProperty(desc) = node.props else {
            return XCTFail("expected widgetProperty props")
        }
        XCTAssertEqual(desc.value, .accessibilityIdentifier("id-x"))
    }

    func testIdentifierChangePlansUpdateAndForcesRebuild() {
        func node(_ id: String) -> GTK4DescriptorNode {
            GTK4DescriptorNode(
                kind: .widgetProperty, typeName: "AccessibilityIdentifierView",
                props: .widgetProperty(GTK4WidgetPropertyDescriptor(value: .accessibilityIdentifier(id))),
                children: [GTK4DescriptorNode(kind: .text, typeName: "Text",
                                              props: .text(GTK4TextDescriptor(content: "x")))])
        }
        let changed = gtkPlanDescriptorTree(
            old: gtkRetainDescriptorTree(gtkIdentifyDescriptorTree(node("a"))),
            new: gtkIdentifyDescriptorTree(node("b")))
        XCTAssertEqual(changed.kind, .update)
        XCTAssertEqual(changed.updateIntent, .widgetPropertyUpdate)
        XCTAssertFalse(gtkCanApplyTextColorHostMutation(plan: changed))

        let same = gtkPlanDescriptorTree(
            old: gtkRetainDescriptorTree(gtkIdentifyDescriptorTree(node("a"))),
            new: gtkIdentifyDescriptorTree(node("a")))
        XCTAssertEqual(same.kind, .reuse)
    }
}

// MARK: - Fixtures and helpers

private final class IdentifierProbe {
    var index: Binding<Int>?
}

private struct IdentifierParent: View {
    let probe: IdentifierProbe
    @SwiftOpenUI.State var index = 0
    var body: some View {
        if probe.index == nil { probe.index = $index }
        return VStack {
            Text("field \(index)").accessibilityIdentifier("field-\(index)")
        }
    }
}

private func gtkWidgetTypeName(_ widget: UnsafeMutablePointer<GtkWidget>) -> String {
    let instance = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self)
    return String(cString: g_type_name(instance.pointee.g_class.pointee.g_type))
}

/// Every identifier in the widget tree, depth first.
private func identifiers(in widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
    var found: [String] = []
    if let id = gtkAccessibilityIdentifier(of: widget) { found.append(id) }
    var child = gtk_widget_get_first_child(widget)
    while let current = child {
        found += identifiers(in: current)
        child = gtk_widget_get_next_sibling(current)
    }
    return found
}

private func presented<V: View>(_ view: V) throws -> (UnsafeMutablePointer<GtkWidget>, UnsafeMutablePointer<GtkWidget>) {
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 300, 200)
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

private func close(_ window: UnsafeMutablePointer<GtkWidget>) {
    gtk_window_destroy(windowPointer(window))
    spin()
}

private func spin() {
    let end = Date().addingTimeInterval(0.1)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}
