import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A drag whose `onChanged` writes to an @Observable model must keep its
/// widget: a full rebuild destroys it and cancels the gesture. Outside a drag
/// an @Observable change must still take the full rebuild, because the narrow
/// path doesn't cover everything the render reads.
final class GTK4ObservableNarrowPathTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: - Outside a drag: full rebuild

    /// A Button's label isn't in its descriptor, so the narrow path would
    /// leave it stale.
    func testButtonLabelFollowsModelOutsideDrag() throws {
        let model = Model()
        let root = try render(ButtonView(model: model))
        defer { g_object_unref(gpointer(root)) }
        for n in 1...3 {
            model.count = n
            spin()
            XCTAssertEqual(buttonLabels(in: root), ["Count: \(n)"])
        }
    }

    // MARK: - During a drag

    func testConsecutiveDragUpdatesKeepTheDraggedWidget() throws {
        let model = Model()
        let root = try render(DragView(model: model))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        // Held, so a recreated widget can't reuse its address.
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }

        emit("begin", on: gesture)
        for n in 1...4 {
            emit("drag-update", on: gesture, Double(n), 0)
            spin()
            XCTAssertEqual(model.count, n, "drag-update \(n) did not reach onChanged")
            XCTAssertEqual(find("GtkDrawingArea", in: root), area, "widget replaced at update \(n)")
            XCTAssertEqual(labels(in: root).first, "\(n)", "text stale at update \(n)")
        }
        emit("end", on: gesture)
        spin()
        XCTAssertNotEqual(find("GtkDrawingArea", in: root), area, "no full rebuild after the drag")
        XCTAssertEqual(buttonLabels(in: root), ["Count: 4"], "label not reconciled after the drag")

        // Observation is still live, including what only the button label reads.
        model.count = 7
        spin()
        XCTAssertEqual(buttonLabels(in: root), ["Count: 7"])
        XCTAssertEqual(labels(in: root).first, "7")
    }

    func testCancelAlsoReconciles() throws {
        let model = Model()
        let root = try render(DragView(model: model))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 5, 0)
        spin()
        emit("cancel", on: gesture)
        spin()
        XCTAssertEqual(buttonLabels(in: root), ["Count: 5"])
    }

    /// A change the narrow path can't apply still rebuilds during a drag, and
    /// the destroyed gesture doesn't stay registered as a drag in flight.
    func testStructuralChangeDuringDragFallsBackToFullRebuild() throws {
        let model = Model()
        let root = try render(DragView(model: model))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: gesture)
        model.showExtra = true
        spin()
        XCTAssertTrue(labels(in: root).contains("extra"))
        // No drag left: the button-only change below needs the full path.
        model.count = 3
        spin()
        XCTAssertEqual(buttonLabels(in: root), ["Count: 3"])
    }

    /// A drag in one host doesn't change how an unrelated host rebuilds.
    func testDragDoesNotAffectOtherHosts() throws {
        let dragged = try render(DragView(model: Model()))
        defer { g_object_unref(gpointer(dragged)) }
        let model = Model()
        let other = try render(ButtonView(model: model))
        defer { g_object_unref(gpointer(other)) }
        let gesture = try XCTUnwrap(dragGesture(in: dragged))
        emit("begin", on: gesture)
        defer { emit("end", on: gesture) }
        model.count = 2
        spin()
        XCTAssertEqual(buttonLabels(in: other), ["Count: 2"])
    }

    /// Each host is reconciled when its own drags are over, even while a drag
    /// in an unrelated host is still in flight.
    func testReconcileDoesNotWaitForDragInAnotherHost() throws {
        let modelA = Model(), modelB = Model()
        let a = try render(DragView(model: modelA))
        defer { g_object_unref(gpointer(a)) }
        let b = try render(DragView(model: modelB))
        defer { g_object_unref(gpointer(b)) }
        let gestureA = try XCTUnwrap(dragGesture(in: a))
        let gestureB = try XCTUnwrap(dragGesture(in: b))
        let areaB = try XCTUnwrap(find("GtkDrawingArea", in: b))
        // Held, so a recreated widget can't reuse its address.
        g_object_ref(gpointer(areaB))
        defer { g_object_unref(gpointer(areaB)) }
        emit("begin", on: gestureA)
        emit("begin", on: gestureB)
        emit("drag-update", on: gestureA, 5, 0)
        emit("drag-update", on: gestureB, 6, 0)
        spin()
        emit("end", on: gestureA)
        spin()
        XCTAssertEqual(buttonLabels(in: a), ["Count: 5"])
        XCTAssertEqual(find("GtkDrawingArea", in: b), areaB, "B rebuilt during its own drag")
        emit("end", on: gestureB)
        spin()
        XCTAssertEqual(buttonLabels(in: b), ["Count: 6"])
    }

    /// With two drags in one host, it waits for the last of them.
    func testReconcileWaitsForAllDragsInTheSameHost() throws {
        let model = Model()
        let root = try render(TwoDragsView(model: model))
        defer { g_object_unref(gpointer(root)) }
        let gestures = dragGestures(in: root)
        XCTAssertEqual(gestures.count, 2)
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        // Held, so a recreated widget can't reuse its address.
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }
        gestures.forEach { emit("begin", on: $0) }
        emit("drag-update", on: gestures[0], 5, 0)
        spin()
        emit("end", on: gestures[0])
        spin()
        XCTAssertEqual(find("GtkDrawingArea", in: root), area, "rebuilt under the second drag")
        emit("end", on: gestures[1])
        spin()
        XCTAssertEqual(buttonLabels(in: root), ["Count: 5"])
    }

    /// A gesture destroyed without "end" or "cancel" still ends its drag.
    func testDestroyingTheGestureEndsTheDrag() throws {
        let model = Model()
        let root = try render(DragView(model: model))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 5, 0)
        spin()
        let controller = OpaquePointer(gesture)
        let widget = try XCTUnwrap(gtk_event_controller_get_widget(controller))
        gtk_widget_remove_controller(widget, controller)
        spin()
        XCTAssertEqual(buttonLabels(in: root), ["Count: 5"])
    }

    /// Describing a nested view uses its initial @State, so a host with a
    /// stateful host below it must not take the narrow path.
    func testNestedStateIsNotOverwrittenDuringDrag() throws {
        NestedChild.lastState = nil
        let model = Model()
        let root = try render(NestedParent(model: model))
        defer { g_object_unref(gpointer(root)) }
        XCTAssertTrue(labels(in: root).contains("0 local 1"), "\(labels(in: root))")
        NestedChild.lastState?.wrappedValue = 2
        spin()
        XCTAssertTrue(labels(in: root).contains("0 local 2"), "\(labels(in: root))")
        let live = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: live)
        model.count = 5
        spin()
        XCTAssertTrue(labels(in: root).contains("5 local 2"), "\(labels(in: root))")
    }

    /// #263: an unrelated sibling with its own @State doesn't cancel the drag.
    /// Its fresh described copy is the same on every pass, so the narrow path
    /// changes nothing in it, and its live state stays.
    func testStatefulSiblingDoesNotCancelTheDrag() throws {
        let model = Model()
        let root = try render(SiblingDragView(model: model))
        defer { g_object_unref(gpointer(root)) }
        let counter = try XCTUnwrap(find("GtkButton", in: root))
        for _ in 1...3 { click(counter); spin() }
        XCTAssertEqual(buttonLabels(in: root), ["clicks: 3"])

        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        // Held, so a recreated widget can't reuse its address.
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }

        emit("begin", on: gesture)
        for n in 1...4 {
            emit("drag-update", on: gesture, Double(n), 0)
            spin()
            XCTAssertEqual(model.count, n, "drag-update \(n) did not reach onChanged")
            XCTAssertEqual(find("GtkDrawingArea", in: root), area, "widget replaced at update \(n)")
            XCTAssertEqual(dragGesture(in: root), gesture, "gesture replaced at update \(n)")
            XCTAssertEqual(labels(in: root).first, "\(n)", "text stale at update \(n)")
            XCTAssertEqual(buttonLabels(in: root), ["clicks: 3"], "sibling's state lost at update \(n)")
        }
        emit("end", on: gesture)
        spin()
        XCTAssertNotEqual(find("GtkDrawingArea", in: root), area, "no full rebuild after the drag")
        XCTAssertEqual(labels(in: root).first, "4")
        XCTAssertEqual(buttonLabels(in: root), ["clicks: 3"], "sibling's state lost after the drag")
    }

    /// A stateful sibling whose described content changes with the drag (a
    /// value its parent passes in) still cancels it: a narrow pass would
    /// write its fresh copy's state over the live one.
    func testStatefulSiblingShowingTheModelStillRebuilds() throws {
        let model = Model()
        let root = try render(SiblingDragView(model: model, siblingShowsModel: true))
        defer { g_object_unref(gpointer(root)) }
        let counter = try XCTUnwrap(find("GtkButton", in: root))
        click(counter)
        spin()
        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 2, 0)
        spin()
        XCTAssertNotEqual(find("GtkDrawingArea", in: root), area, "took the narrow path")
        XCTAssertTrue(labels(in: root).contains("model 2 clicks 1"), "\(labels(in: root))")
    }
}

// MARK: - Fixtures

@Observable private final class Model {
    var count = 0
    var showExtra = false
}

/// #263's shape: a dragged canvas, and a sibling that owns @State.
private struct SiblingDragView: View {
    let model: Model
    var siblingShowsModel = false
    var body: some View {
        VStack {
            Text("\(model.count)")
            Canvas(width: 40, height: 40) { [n = model.count] _, _, _ in _ = n }
                .onDrag(minimumDistance: 0, onChanged: { model.count = Int($0.translation.width) })
            if siblingShowsModel {
                CounterShowingModel(count: model.count)
            } else {
                Counter()
            }
        }
    }
}

private struct Counter: View {
    @SwiftOpenUI.State var clicks = 0
    var body: some View { Button("clicks: \(clicks)") { clicks += 1 } }
}

/// Shows a value its parent passes in, next to its own @State.
private struct CounterShowingModel: View {
    @SwiftOpenUI.State var clicks = 0
    let count: Int
    var body: some View {
        VStack {
            Button("+") { clicks += 1 }
            Text("model \(count) clicks \(clicks)")
        }
    }
}

private struct ButtonView: View {
    let model: Model
    var body: some View { Button("Count: \(model.count)") {} }
}

private struct DragView: View {
    let model: Model
    var body: some View {
        VStack {
            Text("\(model.count)")
            Canvas(width: 40, height: 40) { [n = model.count] _, _, _ in _ = n }
                .onDrag(minimumDistance: 0, onChanged: { model.count = Int($0.translation.width) })
            Button("Count: \(model.count)") {}
            if model.showExtra { Text("extra") }
        }
    }
}

private struct TwoDragsView: View {
    let model: Model
    var body: some View {
        VStack {
            Canvas(width: 40, height: 40) { [n = model.count] _, _, _ in _ = n }
                .onDrag(minimumDistance: 0, onChanged: { model.count = Int($0.translation.width) })
            Text("\(model.count)").onDrag(minimumDistance: 0, onChanged: { _ in })
            Button("Count: \(model.count)") {}
        }
    }
}

private struct NestedParent: View {
    let model: Model
    var body: some View {
        VStack {
            Text("\(model.count)").onDrag(onChanged: { _ in })
            NestedChild(model: model)
        }
    }
}

private struct NestedChild: View {
    nonisolated(unsafe) static var lastState: Binding<Int>?
    @SwiftOpenUI.State var local = 1
    let model: Model
    var body: some View {
        // First evaluation is the render; later describe passes use copies.
        if NestedChild.lastState == nil { NestedChild.lastState = $local }
        return Text("\(model.count) local \(local)")
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

/// Emit the button's "clicked" signal now.
private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}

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

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

private func find(_ name: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { if found == nil, typeName($0) == name { found = $0 } }
    return found
}

private func labels(in root: Widget) -> [String] {
    var result: [String] = []
    walk(root) {
        if gtk_swift_is_label($0) != 0, let text = gtk_label_get_text(OpaquePointer($0)) {
            result.append(String(cString: text))
        }
    }
    return result
}

private func buttonLabels(in root: Widget) -> [String] {
    var result: [String] = []
    walk(root) {
        if typeName($0) == "GtkButton",
           let text = gtk_button_get_label(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkButton.self)) {
            result.append(String(cString: text))
        }
    }
    return result
}

private func dragGesture(in root: Widget) -> gpointer? { dragGestures(in: root).first }

private func dragGestures(in root: Widget) -> [gpointer] {
    var found: [gpointer] = []
    walk(root) { widget in
        guard let list = gtk_widget_observe_controllers(widget) else { return }
        defer { g_object_unref(gpointer(list)) }
        for i in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, i) else { continue }
            defer { g_object_unref(item) }
            if g_object_get_data(item.assumingMemoryBound(to: GObject.self), "gtk-swift-drag-state") != nil {
                found.append(item)
            }
        }
    }
    return found
}

/// Emit a GtkGesture signal ("begin"/"end"/"cancel") or a GtkGestureDrag one.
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
