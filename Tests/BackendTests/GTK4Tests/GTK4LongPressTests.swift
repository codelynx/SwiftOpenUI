import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `onLongPressGesture(minimumDuration:)` waits as long as it says. GTK's own
/// gesture waits from 0.25 to 1 s: any other time was refused with a message,
/// and it waited 0.5 s. (GTK starts its own only for a real press.)
final class GTK4LongPressTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    func testNoMessage() {
        var messages: [String] = []
        withUnsafeMutablePointer(to: &messages) { messages in
            let handler = g_log_set_handler("GLib-GObject", GLogLevelFlags(rawValue: 1 << 3), { _, _, message, messages in
                messages!.assumingMemoryBound(to: [String].self).pointee.append(String(cString: message!))
            }, messages)
            for seconds in [-1, 0, 0.1, 0.25, 0.5, 1, 1.5, 3, .infinity] { _ = gesture(seconds) {} }
            g_log_remove_handler("GLib-GObject", handler)
        }
        XCTAssertEqual(messages, [])
    }

    func testShortAndLongTimes() throws {
        for seconds in [0, 0.1, 1.2] {
            var presses = 0
            let (widget, press) = gesture(seconds) { presses += 1 }
            defer { g_object_unref(gpointer(widget)) }
            emit("begin", on: press)
            if seconds > 0 {
                spin(seconds * 0.6)
                XCTAssertEqual(presses, 0, "\(seconds): early")
            }
            spin(seconds * 0.4 + 0.2)
            XCTAssertEqual(presses, 1, "\(seconds)")
            emit("end", on: press)
            // Again, let go too early.
            if seconds > 0 {
                for signal in ["end", "cancel"] {
                    emit("begin", on: press)
                    spin(seconds * 0.3)
                    emit(signal, on: press)
                    spin(seconds + 0.1)
                    XCTAssertEqual(presses, 1, "\(seconds), \(signal)")
                }
            }
        }
    }

    /// The view goes while it's pressed.
    func testViewGoes() {
        var presses = 0
        let (widget, press) = gesture(0.1) { presses += 1 }
        emit("begin", on: press)
        g_object_unref(gpointer(widget))
        spin(0.3)
        XCTAssertEqual(presses, 0)
    }

    // MARK: - Helpers

    private func gesture(_ seconds: Double, _ action: @escaping () -> Void)
        -> (UnsafeMutablePointer<GtkWidget>, gpointer) {
        let widget = widgetFromOpaque(gtkRenderView(Text("press").onLongPressGesture(minimumDuration: seconds, perform: action)))
        g_object_ref_sink(gpointer(widget))
        let list = gtk_widget_observe_controllers(widget)!
        defer { g_object_unref(gpointer(list)) }
        for i in 0..<g_list_model_get_n_items(list) {
            let item = g_list_model_get_item(list, i)!
            g_object_unref(item)
            if g_type_check_instance_is_a(item.assumingMemoryBound(to: GTypeInstance.self),
                                          gtk_gesture_long_press_get_type()) != 0 { return (widget, item) }
        }
        fatalError("no gesture")
    }

    private func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    }

    private func emit(_ signal: String, on gesture: gpointer) {
        let type = gtk_gesture_long_press_get_type(), id = g_signal_lookup(signal, type)
        var query = GSignalQuery()
        g_signal_query(id, &query)
        var values = [GValue](repeating: GValue(), count: 2)
        g_value_init(&values[0], type)
        g_value_set_object(&values[0], gesture)
        g_value_init(&values[1], query.param_types[0] & ~GType(1))
        g_signal_emitv(&values, id, 0, nil)
        g_value_unset(&values[0])
    }
}
