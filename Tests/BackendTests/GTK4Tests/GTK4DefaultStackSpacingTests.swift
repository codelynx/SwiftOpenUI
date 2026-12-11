#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A VStack with default spacing picks each gap from its two neighbors, as
/// SwiftUI does (`defaultStackSpacing`): text-like neighbors touch, every
/// other pair is 8. An explicit spacing stays uniform, and an HStack's
/// default stays 8.
final class GTK4DefaultStackSpacingTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    // MARK: Pairs

    func testTextsTouch() throws {
        XCTAssertEqual(try gaps(VStack { Text("A"); Text("B"); Text("C") }), [0, 0])
    }

    func testTextAndColorAreEightApart() throws {
        XCTAssertEqual(try gaps(VStack { Text("A"); Color.blue.frame(width: 40, height: 20) }), [8])
        XCTAssertEqual(try gaps(VStack {
            Color.red.frame(width: 40, height: 20)
            Color.blue.frame(width: 40, height: 20)
        }), [8])
    }

    func testTextAndControlsAreEightApart() throws {
        XCTAssertEqual(try gaps(VStack { Text("A"); Button("Tap") {} }), [8])
        XCTAssertEqual(try gaps(VStack { Text("A"); Toggle("On", isOn: .constant(true)) }), [8])
    }

    func testPaddedTextIsNotText() throws {
        XCTAssertEqual(try gaps(VStack { Text("A"); Text("B").padding(4) }), [8])
    }

    /// Modifiers that keep their content's edge.
    func testFrameBackgroundBorderAndColorKeepTheTextEdge() throws {
        XCTAssertEqual(try gaps(VStack {
            Text("A")
            Text("B").frame(width: 60)
            Text("C").background(Color.yellow)
            Text("D").border(Color.red)
            Text("E").foregroundColor(.blue)
            Text("F").background(RoundedRectangle(cornerRadius: 4).fill(Color.yellow))
        }), [0, 0, 0, 0, 0])
        // Other frame shapes: a flexible one, and one that clips its text.
        XCTAssertEqual(try gaps(VStack {
            Text("A")
            Text("B").frame(maxWidth: .infinity)
            Text("Cccccccccc").frame(width: 5)
            Text("D").frame(width: 60, height: 40)
        }), [0, 0, 0])
    }

    func testSymbolSpacesLikeText() throws {
        XCTAssertEqual(try gaps(VStack { Text("A"); Image(systemName: "star.fill") }), [0])
    }

    func testNestedStacksShowTheirEdgeChild() throws {
        XCTAssertEqual(try gaps(VStack {
            VStack { Text("A"); Text("B") }
            VStack { Text("C"); Text("D") }
        }), [0])
        // The inner VStack's bottom is a Color, its top a Text.
        XCTAssertEqual(try gaps(VStack {
            VStack { Text("A"); Color.red.frame(width: 10, height: 10) }
            Text("B")
            VStack { Text("C"); Color.red.frame(width: 10, height: 10) }
        }), [8, 0])
    }

    func testRowIsTextOnlyWhenAllOfItIs() throws {
        XCTAssertEqual(try gaps(VStack { Text("A"); HStack { Text("B"); Text("C") } }), [0])
        XCTAssertEqual(try gaps(VStack { Text("A"); HStack { Text("B"); Spacer(); Text("C") } }), [0])
        XCTAssertEqual(try gaps(VStack {
            Text("A")
            HStack { Text("B"); Color.red.frame(width: 10, height: 10) }
        }), [8])
    }

    func testNoGapBesideASpacer() throws {
        let view = VStack { Color.red.frame(width: 10, height: 10); Spacer(); Color.blue.frame(width: 10, height: 10) }
            .frame(height: 100)
        let y = try childOrigins(view)
        XCTAssertEqual(y.first, 0)
        XCTAssertEqual(y.last, 90, "the Spacer takes all 80; no gaps beside it")
    }

    // MARK: Uniform spacing

    func testExplicitSpacingStaysUniform() throws {
        XCTAssertEqual(try gaps(VStack(spacing: 4) {
            Text("A"); Text("B"); Color.red.frame(width: 10, height: 10)
        }), [4, 4])
        XCTAssertEqual(try gaps(VStack(spacing: 0) { Text("A"); Button("Tap") {} }), [0])
    }

    func testHStackDefaultStaysEight() throws {
        XCTAssertEqual(try hGaps(HStack { Text("A"); Text("B"); Color.red.frame(width: 10, height: 10) }),
                       [8, 8])
    }

    // MARK: Children that change in place

    /// A stateful child that swaps a Text for a Color: its host stays, and
    /// the gap above it follows its content.
    func testStatefulChildChangingKindMovesTheGap() throws {
        swapBinding = nil
        let root = try render(VStack { Text("A"); Swapper() })
        defer { g_object_unref(gpointer(root)) }
        let host = gtk_widget_get_last_child(root)
        XCTAssertEqual(layoutGaps(root), [0])
        swapBinding?.wrappedValue = true
        pump()
        XCTAssertEqual(gtk_widget_get_last_child(root), host, "the stack was rebuilt")
        XCTAssertEqual(layoutGaps(root), [8])
        swapBinding?.wrappedValue = false
        pump()
        XCTAssertEqual(layoutGaps(root), [0])
    }

    /// An `if` in a stateful view's stack adds and removes a child.
    func testConditionalChildTogglesItsGap() throws {
        conditionalBinding = nil
        let root = try render(ConditionalStack())
        defer { g_object_unref(gpointer(root)) }
        XCTAssertEqual(layoutGaps(try stack(in: root)), [0])
        conditionalBinding?.wrappedValue = true
        pump()
        XCTAssertEqual(layoutGaps(try stack(in: root)), [0, 8])
        conditionalBinding?.wrappedValue = false
        pump()
        XCTAssertEqual(layoutGaps(try stack(in: root)), [0])
    }
}

// MARK: - Fixtures

private nonisolated(unsafe) var swapBinding: Binding<Bool>?

private struct Swapper: View {
    @SwiftOpenUI.State var color = false
    var body: some View {
        if swapBinding == nil { swapBinding = $color }
        return Group {
            if color { Color.red.frame(width: 10, height: 10) } else { Text("B") }
        }
    }
}

private nonisolated(unsafe) var conditionalBinding: Binding<Bool>?

private struct ConditionalStack: View {
    @SwiftOpenUI.State var show = false
    var body: some View {
        if conditionalBinding == nil { conditionalBinding = $show }
        return VStack {
            Text("A")
            Text("B")
            if show { Color.red.frame(width: 10, height: 10) }
        }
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

private func pump() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

/// The VStack container inside a state host.
private func stack(in root: Widget) throws -> Widget {
    var cur: Widget? = root
    while let w = cur {
        if gtk_widget_get_first_child(w) != nil, gtk_widget_get_first_child(w) != gtk_widget_get_last_child(w) {
            return w
        }
        cur = gtk_widget_get_first_child(w)
    }
    throw XCTSkip("no stack found")
}

private func children(_ widget: Widget) -> [Widget] {
    var out: [Widget] = []
    var cur = gtk_widget_get_first_child(widget)
    while let c = cur {
        if gtk_widget_get_visible(c) != 0 { out.append(c) }
        cur = gtk_widget_get_next_sibling(c)
    }
    return out
}

/// Allocates `root` at its natural size; its visible children's bounds in it.
private func childBounds(_ root: Widget, in top: Widget? = nil) -> [graphene_rect_t] {
    let top = top ?? root
    var width: gint = 0, height: gint = 0
    gtk_widget_measure(top, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
    gtk_widget_measure(top, GTK_ORIENTATION_VERTICAL, width, nil, &height, nil, nil)
    gtk_widget_allocate(top, width, height, -1, nil)
    return children(root).map { child in
        var b = graphene_rect_t()
        _ = gtk_widget_compute_bounds(child, root, &b)
        return b
    }
}

/// The vertical gap between each pair of `stack`'s visible children.
private func layoutGaps(_ stack: Widget) -> [Int] {
    var top = stack
    while let parent = gtk_widget_get_parent(top) { top = parent }
    let b = childBounds(stack, in: top)
    guard b.count > 1 else { return [] }
    return (0..<(b.count - 1)).map {
        Int((b[$0 + 1].origin.y - (b[$0].origin.y + b[$0].size.height)).rounded())
    }
}

private func gaps<V: View>(_ view: V) throws -> [Int] {
    let root = try render(view)
    defer { g_object_unref(gpointer(root)) }
    return layoutGaps(root)
}

private func hGaps<V: View>(_ view: V) throws -> [Int] {
    let root = try render(view)
    defer { g_object_unref(gpointer(root)) }
    let b = childBounds(root)
    guard b.count > 1 else { return [] }
    return (0..<(b.count - 1)).map {
        Int((b[$0 + 1].origin.x - (b[$0].origin.x + b[$0].size.width)).rounded())
    }
}

private func childOrigins<V: View>(_ view: V) throws -> [Int] {
    let root = try render(view)
    defer { g_object_unref(gpointer(root)) }
    // The frame wraps the stack: find the widget with 3 children.
    var stack: Widget = root
    while children(stack).count < 3, let first = gtk_widget_get_first_child(stack) { stack = first }
    return childBounds(stack, in: root).map { Int($0.origin.y.rounded()) }
}
#endif
