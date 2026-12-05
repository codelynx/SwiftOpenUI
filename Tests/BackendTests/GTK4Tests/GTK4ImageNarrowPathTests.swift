import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Issue #109: an `Image` anywhere in a host disabled the narrow path for the
/// whole host, because the planner rejected every opaque leaf. SimplePaint's
/// tool icons did this, so its Canvas never redrew during a drag: the narrow
/// pass was refused, and the full-rebuild fallback was skipped as "inputs
/// unchanged" because the Canvas reads its strokes at draw time, not in body.
/// An opaque leaf whose `leafValue` records everything it shows, unchanged,
/// is now accepted; a changed one still forces the full rebuild.
final class GTK4ImageNarrowPathTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: - Planner

    private func plan<A: View, B: View>(from old: A, to new: B) -> GTK4DescriptorPlan {
        gtkPlanDescriptorTree(
            old: gtkRetainDescriptorTree(gtkIdentifyDescriptorTree(gtkDescribeView(old))),
            new: gtkIdentifyDescriptorTree(gtkDescribeView(new))
        )
    }

    func testUnchangedImageAllowsTheNarrowPath() {
        let view = VStack { Image(systemName: "pencil"); Text("a") }
        let next = VStack { Image(systemName: "pencil"); Text("b") }
        XCTAssertTrue(gtkCanApplyTextColorHostMutation(plan: plan(from: view, to: next)))
    }

    func testChangedImageStillForcesTheFullRebuild() {
        let view = VStack { Image(systemName: "pencil"); Text("a") }
        let next = VStack { Image(systemName: "eraser"); Text("a") }
        XCTAssertFalse(
            gtkCanApplyTextColorHostMutation(plan: plan(from: view, to: next)),
            "a changed image must not be skipped by the narrow path"
        )
    }

    func testLeafWithoutAValueStillBlocks() {
        // Body = Never, not describable, nothing known about what it shows.
        let view = VStack { OpaqueLeaf(); Text("a") }
        let next = VStack { OpaqueLeaf(); Text("b") }
        XCTAssertFalse(gtkCanApplyTextColorHostMutation(plan: plan(from: view, to: next)))
    }

    // MARK: - SimplePaint shape

    func testCanvasNextToAnImageRedrawsDuringADrag() throws {
        let root = try render(PaintLikeView())
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        // Held, so a recreated widget can't reuse its address.
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }

        let initial = drawnPass(of: area)
        emit("begin", on: gesture)
        emit("drag-begin", on: gesture, 10, 10)
        for n in 1...3 {
            emit("drag-update", on: gesture, Double(n * 5), 0)
            spin()
            XCTAssertEqual(find("GtkDrawingArea", in: root), area, "canvas rebuilt at update \(n)")
            XCTAssertGreaterThan(
                drawnPass(of: area), initial,
                "canvas still has the draw closure from before update \(n): it won't redraw"
            )
            XCTAssertEqual(PaintLikeView.drawnPoints(area: area), n, "stale strokes at update \(n)")
        }
        emit("drag-end", on: gesture, 15, 0)
        emit("end", on: gesture)
        spin()
    }
}

// MARK: - Fixtures

private struct OpaqueLeaf: View {
    typealias Body = Never
    var body: Never { fatalError() }
}

extension OpaqueLeaf: GTKRenderable {
    func gtkCreateWidget() -> OpaquePointer {
        opaqueFromWidget(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!)
    }
}

/// SimplePaint's shape: icons beside a Canvas whose draw closure reads
/// `@State` lazily (at draw time), and a drag that appends to it.
private struct PaintLikeView: View {
    nonisolated(unsafe) static var describePass = 0
    nonisolated(unsafe) static var lastDraw: (pass: Int, points: Int) = (-1, -1)

    @SwiftOpenUI.State var points: [Double] = []

    var body: some View {
        PaintLikeView.describePass += 1
        return HStack(spacing: 0) {
            VStack {
                Image(systemName: "pencil")
                Image(systemName: "eraser")
            }
            Canvas(width: 200, height: 100) { [pass = PaintLikeView.describePass] _, _, _ in
                // `points` is read here, at draw time, as SimplePaint does.
                PaintLikeView.lastDraw = (pass, points.count)
            }
            .onDrag(minimumDistance: 1, onChanged: { value in
                points.append(value.location.x)
            })
        }
    }

    /// Run the canvas's current draw closure without cairo; it touches no context.
    static func runDraw(area: Widget) {
        let gobject = UnsafeMutableRawPointer(area).assumingMemoryBound(to: GObject.self)
        guard let raw = g_object_get_data(gobject, "gtk-swift-canvas-draw-box") else { return }
        let box = Unmanaged<SizedDrawClosureBox>.fromOpaque(raw).takeUnretainedValue()
        lastDraw = (-1, -1)
        box.closure(DrawingContext(cr: OpaquePointer(bitPattern: 0x10)!), 200, 100)
    }

    static func drawnPoints(area: Widget) -> Int {
        runDraw(area: area)
        return lastDraw.points
    }
}

/// The describe pass whose draw closure the canvas currently holds.
private func drawnPass(of area: Widget) -> Int {
    PaintLikeView.runDraw(area: area)
    return PaintLikeView.lastDraw.pass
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

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func find(_ name: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) {
        if found == nil, String(cString: g_type_name(gtk_swift_get_widget_type($0))) == name { found = $0 }
    }
    return found
}

private func dragGesture(in root: Widget) -> gpointer? {
    var found: gpointer?
    walk(root) { widget in
        guard found == nil, let list = gtk_widget_observe_controllers(widget) else { return }
        defer { g_object_unref(gpointer(list)) }
        for i in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, i) else { continue }
            defer { g_object_unref(item) }
            if found == nil,
               g_object_get_data(item.assumingMemoryBound(to: GObject.self), "gtk-swift-drag-state") != nil {
                found = item
            }
        }
    }
    return found
}

/// Emit a GtkGesture signal ("begin"/"end") or a GtkGestureDrag one.
private func emit(_ signal: String, on gesture: gpointer, _ args: Double...) {
    let type = gtk_gesture_drag_get_type()
    let id = g_signal_lookup(signal, type)
    XCTAssertNotEqual(id, 0, "no signal \(signal)")
    var query = GSignalQuery()
    g_signal_query(id, &query)
    var values = [GValue](repeating: GValue(), count: 1 + Int(query.n_params))
    values.withUnsafeMutableBufferPointer { v in
        g_value_init(&v[0], type)
        g_value_set_object(&v[0], gesture)
        for i in 0..<Int(query.n_params) {
            // Drop G_SIGNAL_TYPE_STATIC_SCOPE, the flag in the lowest bit.
            g_value_init(&v[i + 1], query.param_types[i] & ~GType(1))
            if i < args.count { g_value_set_double(&v[i + 1], args[i]) }
        }
        g_signal_emitv(v.baseAddress, id, 0, nil)
        for i in v.indices { g_value_unset(&v[i]) }
    }
}
