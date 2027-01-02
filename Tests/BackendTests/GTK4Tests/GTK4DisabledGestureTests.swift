import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A tap, long press or drag inside `.disabled(true)` doesn't run; one around
/// it does, also around a disabled control, which hears no events itself.
final class GTK4DisabledGestureTests: XCTestCase {
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0 || gtk_init_check() != 0, "GTK not available")
        ran = []
    }

    override func tearDown() {
        windows.forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.01)
    }

    func testGesturesInsideAndAround() {
        for (name, view) in contents {
            XCTAssertEqual(use(show(gestures("in", view))), all("in"), name)
            XCTAssertEqual(use(show(gestures("in", view).disabled(false))), all("in"), name)
            XCTAssertEqual(use(show(gestures("in", view).disabled(true))), [], name)
            XCTAssertEqual(use(show(VStack { gestures("in", view).disabled(false) }.disabled(true))), [], name)
            XCTAssertEqual(use(show(gestures("out", view.disabled(true)))), all("out"), name)
            XCTAssertEqual(use(show(gestures("out", gestures("in", view).disabled(true)))), all("out"), name)
        }
    }

    func testSwitchingOnAndOff() {
        for (name, view) in contents {
            let model = Model()
            let window = show(Switched(model: model, content: view))
            for (step, off) in [true, false, true, false].enumerated() {
                XCTAssertEqual(use(window), step % 2 == 0 ? all("in") : [], "\(name), \(step)")
                model.off = off
                settleWindows(atLeast: 0.05)
            }
        }
    }

    /// The box around a disabled control changes nothing about its place.
    func testADisabledControlKeepsItsPlace() throws {
        let controls: [(String, AnyView)] = [
            ("button", AnyView(Button("control") {})),
            ("wide button", AnyView(Button {} label: { Text("control").frame(maxWidth: .infinity) })),
            ("field", AnyView(TextField("control", text: .constant("")))),
            ("toggle", AnyView(Toggle("control", isOn: .constant(true)))),
            ("slider", AnyView(Slider(value: .constant(0.5), in: 0...1))),
        ]
        for (name, control) in controls {
            func frame(_ view: AnyView) throws -> [Double] {
                let window = show(AnyView(HStack { Text("before"); view; Text("after") }))
                let root = gtk_window_get_child(window)!
                var found: UnsafeMutablePointer<GtkWidget>?
                walk(root) { if found == nil, gtk_widget_get_sensitive($0) == 0 { found = $0 } }
                var bounds = graphene_rect_t()
                let widget = try XCTUnwrap(found, name)
                XCTAssertTrue(gtk_widget_compute_bounds(widget, root, &bounds) != 0)
                return [bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height].map(Double.init)
            }
            XCTAssertEqual(try frame(AnyView(control.disabled(true).onTapGesture {})),
                           try frame(AnyView(control.disabled(true))), name)
        }
    }

    // MARK: - Helpers

    private var contents: [(String, AnyView)] {
        [("text", AnyView(Text("some text"))),
         ("button", AnyView(Button("some text") {})),
         ("frame", AnyView(Text("text").frame(width: 120, height: 60))),
         ("row", AnyView(HStack { Text("one"); Button("two") {} }))]
    }

    private func all(_ name: String) -> [String] { ["tap", "press", "drag", "end"].map { "\(name) \($0)" }.sorted() }

    private func gestures(_ name: String, _ view: some View) -> AnyView {
        AnyView(view.onTapGesture { ran.append("\(name) tap") }
            .onLongPressGesture { ran.append("\(name) press") }
            .onDrag(minimumDistance: 0, onChanged: { _ in ran.append("\(name) drag") },
                    onEnded: { _ in ran.append("\(name) end") }))
    }

    private struct Switched: View {
        @ObservedObject var model: Model
        let content: AnyView
        var body: some View {
            content.onTapGesture { ran.append("in tap") }
                .onLongPressGesture { ran.append("in press") }
                .onDrag(minimumDistance: 0, onChanged: { _ in ran.append("in drag") }, onEnded: { _ in ran.append("in end") })
                .disabled(model.off)
        }
    }

    private func show(_ view: some View) -> UnsafeMutablePointer<GtkWindow> {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 400, 200)
        gtk_window_set_child(window, widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
        return window
    }

    /// What runs for a tap, long press and drag in the middle of the content:
    /// GTK gives events there to the widget it picks and those around it.
    private func use(_ window: UnsafeMutablePointer<GtkWindow>) -> [String] {
        ran = []
        let root = gtk_window_get_child(window)!
        var place = root
        walk(root) { if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkLabel" { place = $0 } }
        var bounds = graphene_rect_t()
        _ = gtk_widget_compute_bounds(place, root, &bounds)
        var widget = gtk_widget_pick(root, Double(bounds.origin.x + bounds.size.width / 2),
                                     Double(bounds.origin.y + bounds.size.height / 2), GTK_PICK_DEFAULT)
        while let current = widget {
            let list = gtk_widget_observe_controllers(current)!
            for i in 0..<g_list_model_get_n_items(list) {
                let item = g_list_model_get_item(list, i)!
                g_object_unref(item)
                for (type, signals) in [(gtk_gesture_click_get_type(), ["pressed", "released"]),
                                        (gtk_gesture_long_press_get_type(), ["pressed"]),
                                        (gtk_gesture_drag_get_type(), ["drag-begin", "drag-update", "drag-end"])]
                where g_type_check_instance_is_a(item.assumingMemoryBound(to: GTypeInstance.self), type) != 0 {
                    signals.forEach { emit($0, type, on: item) }
                }
            }
            g_object_unref(gpointer(list))
            widget = current == root ? nil : gtk_widget_get_parent(current)
        }
        return ran.sorted()
    }
}

private final class Model: SwiftOpenUI.ObservableObject { @SwiftOpenUI.Published var off = false }

nonisolated(unsafe) private var ran: [String] = []

/// With a first press, at 0, 0.
private func emit(_ signal: String, _ type: GType, on gesture: gpointer) {
    let id = g_signal_lookup(signal, type)
    var query = GSignalQuery()
    g_signal_query(id, &query)
    var values = [GValue](repeating: GValue(), count: 1 + Int(query.n_params))
    g_value_init(&values[0], type)
    g_value_set_object(&values[0], gesture)
    for i in 0..<Int(query.n_params) {
        // Without G_SIGNAL_TYPE_STATIC_SCOPE, the lowest bit.
        let type = query.param_types[i] & ~GType(1)
        g_value_init(&values[i + 1], type)
        if type == GType(6 << 2) { g_value_set_int(&values[i + 1], 1) } // G_TYPE_INT
    }
    g_signal_emitv(values, id, 0, nil)
    for i in values.indices { g_value_unset(&values[i]) }
}

private func walk(_ widget: UnsafeMutablePointer<GtkWidget>, _ visit: (UnsafeMutablePointer<GtkWidget>) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let current = child {
        walk(current, visit)
        child = gtk_widget_get_next_sibling(current)
    }
}
