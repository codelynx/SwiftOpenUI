import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// What Escape does in a sheet, cover, alert or dialog, as measured in
/// SwiftUI on macOS 27.3.1. Real mapped windows; the key is given to their
/// key controllers.
final class GTK4EscapeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    func testSheet() {
        for content in [Content.text, .field] {
            check("\(content)", closes: true, log: ["dismissed"]) { Sheet(content: content) }
        }
    }

    /// Runs that button only, and not one in the window behind.
    func testCancelActionButtonInASheet() {
        check("sheet", closes: false, log: ["cancel tapped"]) { Sheet(content: .cancelButton) }
        check("behind", closes: true, log: ["dismissed"]) {
            VStack {
                Button("Behind") { log.append("behind tapped") }.keyboardShortcut(.cancelAction)
                Sheet(content: .text)
            }
        }
    }

    func testExitCommandInASheet() {
        check("sheet", closes: false, log: ["exit"]) { Sheet(content: .exitCommand) }
    }

    /// Asks first, and Escape again keeps the sheet.
    func testSheetThatAsks() {
        with(Sheet(content: .asking)) {
            let sheet = windows()
            escape(sheet[0])
            XCTAssertEqual(windows().count, 2, "didn't ask")
            XCTAssertEqual(open?.wrappedValue, true)
            if let question = windows().first(where: { $0 != sheet[0] }) { escape(question) }
            XCTAssertEqual(windows(), sheet)
            XCTAssertEqual(log, ["keep"])
        }
    }

    func testCover() {
        check("cover", closes: false, log: []) { Cover(cancel: false) }
        check("cover with a button", closes: false, log: ["cancel tapped"]) { Cover(cancel: true) }
    }

    func testAlert() {
        check("cancel", closes: true, log: ["Cancel"]) { Alert(buttons: [button("Go"), button("Cancel", .cancel)]) }
        check("one button", closes: false, log: []) { Alert(buttons: [button("Go")]) }
        check("the default OK", closes: false, log: []) { Alert(buttons: nil) }
        check("no cancel", closes: true, log: []) { Alert(buttons: [button("Go"), button("Delete", .destructive)]) }
    }

    func testConfirmationDialog() {
        check("no cancel", closes: true, log: []) { Dialog(buttons: [button("Go")]) }
        check("cancel", closes: true, log: ["Cancel"]) { Dialog(buttons: [button("Go"), button("Cancel", .cancel)]) }
    }

    /// Another shortcut in a sheet works there; Shift-Escape isn't Escape.
    func testOtherKeys() {
        with(Sheet(content: .saveButton)) {
            let sheet = windows()
            XCTAssertTrue(press(sheet[0], guint(GDK_KEY_s), state: 4))
            XCTAssertEqual(log, ["save tapped"])
            XCTAssertFalse(press(sheet[0], guint(GDK_KEY_Escape), state: 1))
            XCTAssertFalse(press(sheet[0], guint(GDK_KEY_a), state: 0))
            // With Caps Lock on it is.
            XCTAssertTrue(press(sheet[0], guint(GDK_KEY_Escape), state: 2))
            XCTAssertEqual(windows(), [])
        }
    }

    /// The scope of a sheet's shortcuts doesn't go to a window opened from it.
    func testShortcutScope() {
        var environment = EnvironmentValues()
        environment.windowID = 1
        XCTAssertEqual(environment.gtkShortcutScope, 1)
        environment.gtkShortcutScope = 5
        XCTAssertEqual(environment.gtkShortcutScope, 5)
        environment.windowID = 2
        XCTAssertEqual(environment.gtkShortcutScope, 2)
    }

    // MARK: - Helpers

    private func check<V: View>(_ name: String, closes: Bool, log expected: [String], line: UInt = #line,
                                _ view: () -> V) {
        with(view(), line: line) {
            let before = windows()
            escape(before[0])
            XCTAssertEqual(windows(), closes ? [] : before, name, line: line)
            XCTAssertEqual(open?.wrappedValue, !closes, name, line: line)
            XCTAssertEqual(log, expected, name, line: line)
        }
    }

    private func with<V: View>(_ view: V, line: UInt = #line, _ body: () -> Void) {
        (open, log) = (nil, [])
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        settleWindows(atLeast: 0.1)
        open?.wrappedValue = true
        settleWindows(atLeast: 0.1)
        if windows().count == 1 { body() } else { XCTFail("nothing presented", line: line) }
        gtk_window_destroy(windowPointer(window))
        settleWindows(atLeast: 0.1)
        windows().forEach { gtk_window_destroy(windowPointer($0)) }
    }

    private func button(_ label: String, _ role: AlertButtonRole = .default) -> AlertButton {
        AlertButton(label, role: role) { log.append(label) }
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
nonisolated(unsafe) private var log: [String] = []

private func expose(_ binding: Binding<Bool>) {
    if gtkCurrentPassLifecycle()?.recorder.isInPass == true { open = binding }
}

private enum Content { case text, field, cancelButton, exitCommand, saveButton, asking }

private struct Sheet: View {
    let content: Content
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        expose($isOpen)
        return Text("presenter").sheet(isPresented: $isOpen, onDismiss: { log.append("dismissed") }) {
            switch content {
            case .text: Text("sheet")
            case .field: TextField("name", text: .constant("typed"))
            case .cancelButton: Button("Cancel") { log.append("cancel tapped") }.keyboardShortcut(.cancelAction)
            case .exitCommand: Text("sheet").onExitCommand { log.append("exit") }
            case .saveButton: Button("Save") { log.append("save tapped") }.keyboardShortcut("s")
            case .asking: Editor()
            }
        }
    }
}

private struct Editor: View {
    @SwiftOpenUI.State private var asking = false
    var body: some View {
        Text("editor").dismissalConfirmationDialog("Discard?", shouldPresent: $asking, actions: [
            AlertButton("Discard", role: .destructive) { log.append("discard") },
            AlertButton("Keep", role: .cancel) { log.append("keep") },
        ])
    }
}

private struct Cover: View {
    let cancel: Bool
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        expose($isOpen)
        return Text("presenter").fullScreenCover(isPresented: $isOpen, onDismiss: { log.append("dismissed") }) {
            if cancel {
                Button("Cancel") { log.append("cancel tapped") }.keyboardShortcut(.cancelAction)
            } else {
                Text("cover")
            }
        }
    }
}

private struct Alert: View {
    let buttons: [AlertButton]?
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.ViewBuilder
    var body: some View {
        let _ = expose($isOpen)
        if let buttons {
            Text("presenter").alert("Alert", isPresented: $isOpen, actions: buttons)
        } else {
            Text("presenter").alert("Alert", isPresented: $isOpen, message: "message")
        }
    }
}

private struct Dialog: View {
    let buttons: [AlertButton]
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        expose($isOpen)
        return Text("presenter").confirmationDialog("Dialog", isPresented: $isOpen, titleVisibility: .visible,
                                                    actions: buttons, message: "message")
    }
}
