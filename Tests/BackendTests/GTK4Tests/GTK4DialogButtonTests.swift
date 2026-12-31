import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// The buttons of alerts and confirmation dialogs, and what Return and Escape
/// press, by core's `DialogButtons`. Real mapped windows; Escape is given to
/// their key controllers, and Return does what GTK does with it.
final class GTK4DialogButtonTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    func testAlert() throws {
        try check(.alert, [], shows: ["OK"], return: .closes, escape: .stays)
        try check(.alert, ["Go"], shows: ["Go"], return: .presses("Go"), escape: .stays)
        try check(.alert, ["Go", "Wait"], shows: ["Go", "Wait"], return: .presses("Go"), escape: .stays)
        try check(.alert, ["-No", "Go"], shows: ["Go", "No"], return: .presses("Go"), escape: .presses("No"))
        try check(.alert, ["-No"], shows: ["No"], return: .stays, escape: .presses("No"))
        try check(.alert, ["!Delete"], shows: ["Delete", "Cancel"], return: .stays, escape: .closes)
        try check(.alert, ["Go", "!Delete"], shows: ["Go", "Delete", "Cancel"], return: .presses("Go"), escape: .closes)
        try check(.alert, ["!Delete", "-No"], shows: ["Delete", "No"], return: .stays, escape: .presses("No"))
    }

    func testConfirmationDialog() throws {
        try check(.dialog, [], shows: ["OK"], return: .closes, escape: .stays)
        try check(.dialog, ["Go"], shows: ["Go", "Cancel"], return: .presses("Go"), escape: .closes)
        try check(.dialog, ["Go", "Wait"], shows: ["Go", "Wait", "Cancel"], return: .presses("Go"), escape: .closes)
        try check(.dialog, ["-No", "Go"], shows: ["Go", "No"], return: .presses("Go"), escape: .presses("No"))
        try check(.dialog, ["!Delete"], shows: ["Delete", "Cancel"], return: .stays, escape: .closes)
    }

    /// A sheet's question: an added Cancel keeps the sheet.
    func testSheetsQuestion() throws {
        for (key, closesSheet) in [("Escape", false), ("Return", true)] {
            try presented(.question, ["Discard"]) { sheet in
                gtk_window_close(windowPointer(sheet))
                spin()
                let question = try XCTUnwrap(windows().first { $0 != sheet }, "didn't ask")
                XCTAssertEqual(labels(in: question), ["Discard", "Cancel"])
                if key == "Return" { pressReturn(question) } else { escape(question) }
                XCTAssertEqual(windows(), closesSheet ? [] : [sheet], key)
                XCTAssertEqual(open?.wrappedValue, !closesSheet, key)
                XCTAssertEqual(log, closesSheet ? ["Discard, true"] : [], key)
            }
        }
    }

    /// With the focus moved to a button, Return presses that one.
    func testReturnOnAFocusedButton() throws {
        for kind in [Kind.alert, .dialog] {
            try presented(kind, ["Go", "-No"]) { dialog in
                gtk_widget_grab_focus(buttons(in: dialog)[1])
                pressReturn(dialog)
                XCTAssertEqual(log, ["No, true"], "\(kind)")
                XCTAssertEqual(windows(), [], "\(kind)")
            }
        }
    }

    /// The buttons change while the dialog is open: so do the keys.
    func testKeysFollow() throws {
        for kind in [Kind.alert, .dialog] {
            try presented(kind, ["Go", "-No"]) { dialog in
                written?.wrappedValue = ["!Delete", "Go", "-No"]
                spin()
                XCTAssertEqual(labels(in: dialog), ["Delete", "Go", "No"])
                pressReturn(dialog)
                XCTAssertEqual(windows(), [dialog], "\(kind): Return pressed a destructive button")
                // In place: only the role changes.
                written?.wrappedValue = ["Delete", "Go", "-No"]
                spin()
                pressReturn(dialog)
                XCTAssertEqual(log, ["Delete, true"], "\(kind)")
            }
        }
    }

    // MARK: - Helpers

    private enum Effect: Equatable {
        /// Runs the button's action and closes the dialog.
        case presses(String)
        /// A button without an action of the app's.
        case closes
        case stays
    }

    private func check(_ kind: Kind, _ given: [String], shows: [String], return onReturn: Effect, escape onEscape: Effect,
                       line: UInt = #line) throws {
        for (key, effect) in [("Return", onReturn), ("Escape", onEscape)] {
            try presented(kind, given, line: line) { dialog in
                let name = "\(kind) \(given), \(key)"
                XCTAssertEqual(labels(in: dialog), shows, name, line: line)
                if key == "Return" { pressReturn(dialog) } else { escape(dialog) }
                XCTAssertEqual(windows(), effect == .stays ? [dialog] : [], name, line: line)
                XCTAssertEqual(open?.wrappedValue, effect == .stays, name, line: line)
                // The action runs while `isPresented` is still true.
                var expected: [String] = []
                if case .presses(let label) = effect { expected = ["\(label), true"] }
                XCTAssertEqual(log, expected, name, line: line)
            }
        }
    }

    private func presented(_ kind: Kind, _ given: [String], line: UInt = #line, _ body: (Widget) throws -> Void) throws {
        (open, written, log) = (nil, nil, [])
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Presenter(kind: kind, given: given))))
        gtk_window_present(windowPointer(window))
        spin()
        open?.wrappedValue = true
        spin()
        defer {
            gtk_window_destroy(windowPointer(window))
            spin()
            windows().forEach { gtk_window_destroy(windowPointer($0)) }
        }
        try body(try XCTUnwrap(windows().first, "nothing presented", line: line))
    }

    private func spin() { settleWindows(atLeast: 0.1) }

    private func buttons(in window: Widget) -> [Widget] {
        func all(_ root: Widget) -> [Widget] {
            var found = gtkTestWidgetTypeName(root) == "GtkButton" ? [root] : []
            var child = gtk_widget_get_first_child(root)
            while let c = child { found += all(c); child = gtk_widget_get_next_sibling(c) }
            return found
        }
        return gtk_window_get_child(windowPointer(window)).map(all) ?? []
    }

    private func labels(in window: Widget) -> [String] {
        buttons(in: window).map {
            String(cString: gtk_button_get_label(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkButton.self)))
        }
    }

    /// GTK gives Return to the focused button, else to the window, which
    /// presses its default button.
    private func pressReturn(_ window: Widget) {
        if let focus = gtk_window_get_focus(windowPointer(window)), buttons(in: window).contains(focus) {
            gtk_widget_activate(focus)
        } else {
            gtk_widget_activate_default(window)
        }
        // A button stays pressed for a moment first.
        settleWindows(atLeast: 0.4)
    }

    private func escape(_ window: Widget) { press(window, guint(GDK_KEY_Escape), state: 0) }

    /// Give the key to the window's key controllers: those that see it on
    /// its way to the focused view first, then those on its way back.
    @discardableResult
    private func press(_ window: Widget, _ key: guint, state: guint) -> Bool {
        g_object_ref(gpointer(window))
        defer {
            g_object_unref(gpointer(window))
            settleWindows(atLeast: 0.1)
        }
        let list = gtk_widget_observe_controllers(window)!
        defer { g_object_unref(gpointer(list)) }
        let controllers = (0..<g_list_model_get_n_items(list)).compactMap { g_list_model_get_item(list, $0) }
        defer { controllers.forEach { g_object_unref($0) } }
        for phase in [GTK_PHASE_CAPTURE, GTK_PHASE_BUBBLE] {
            for controller in controllers
            where g_type_check_instance_is_a(controller.assumingMemoryBound(to: GTypeInstance.self),
                                             gtk_event_controller_key_get_type()) != 0
                && gtk_event_controller_get_propagation_phase(OpaquePointer(controller)) == phase {
                if emit(controller, key, state) { return true }
            }
        }
        return false
    }

    private func emit(_ controller: gpointer, _ key: guint, _ state: guint) -> Bool {
        let type = gtk_event_controller_key_get_type()
        let signal = g_signal_lookup("key-pressed", type)
        var query = GSignalQuery()
        g_signal_query(signal, &query)
        var values = [GValue](repeating: GValue(), count: 4)
        g_value_init(&values[0], type)
        g_value_set_object(&values[0], controller)
        g_value_init(&values[1], query.param_types[0])
        g_value_set_uint(&values[1], key)
        g_value_init(&values[2], query.param_types[1])
        g_value_set_uint(&values[2], 0)
        g_value_init(&values[3], query.param_types[2])
        g_value_set_flags(&values[3], state)
        var handled = GValue()
        g_value_init(&handled, query.return_type)
        g_signal_emitv(&values, signal, 0, &handled)
        for i in values.indices { g_value_unset(&values[i]) }
        return g_value_get_boolean(&handled) != 0
    }

    /// The windows opened from another one.
    private func windows() -> [Widget] {
        let list = gtk_window_get_toplevels()!
        return (0..<g_list_model_get_n_items(list)).compactMap { i in
            guard let item = g_list_model_get_item(list, i) else { return nil }
            defer { g_object_unref(item) }
            let window = item.assumingMemoryBound(to: GtkWidget.self)
            return gtk_window_get_transient_for(windowPointer(window)) == nil ? nil : window
        }
    }
}

// MARK: - Fixtures

private typealias Widget = UnsafeMutablePointer<GtkWidget>

nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var written: Binding<[String]>?
nonisolated(unsafe) private var log: [String] = []

private enum Kind { case alert, dialog, question }

private struct Presenter: View {
    let kind: Kind
    @SwiftOpenUI.State private var given: [String]
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var isAsking = false

    init(kind: Kind, given: [String]) {
        self.kind = kind
        _given = SwiftOpenUI.State(wrappedValue: given)
    }

    /// "!" marks a destructive one, "-" a cancel button.
    private var actions: [AlertButton] {
        given.map { written in
            let label = written.trimmingCharacters(in: CharacterSet(charactersIn: "!-"))
            return AlertButton(label, role: written.hasPrefix("!") ? .destructive : written.hasPrefix("-") ? .cancel : .default) {
                log.append("\(label), \(open?.wrappedValue == true)")
            }
        }
    }

    @SwiftOpenUI.ViewBuilder var body: some View {
        let _ = { if gtkCurrentPassLifecycle()?.recorder.isInPass == true { (open, written) = ($isOpen, $given) } }()
        switch kind {
        case .alert: Text("presenter").alert("Alert", isPresented: $isOpen, actions: actions, message: "message")
        case .dialog: Text("presenter").confirmationDialog("Dialog", isPresented: $isOpen, actions: actions)
        case .question:
            Text("presenter").sheet(isPresented: $isOpen) {
                Text("sheet").dismissalConfirmationDialog("Discard?", shouldPresent: $isAsking, actions: actions)
            }
        }
    }
}
