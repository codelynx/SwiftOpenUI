import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A button in an alert or confirmation dialog runs its action, closes the
/// dialog and resets `isPresented`, so the dialog can be presented again,
/// as in SwiftUI. (A button destroyed the dialog without resetting it; only
/// closing the window did.) Real mapped window.
final class GTK4AlertButtonDismissTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testAlertButtonResetsIsPresented() throws { try assertButtonDismisses(.alert, button: "OK") }
    func testAlertCancelButtonResetsIsPresented() throws { try assertButtonDismisses(.alert, button: "Cancel") }
    func testConfirmationDialogButtonResetsIsPresented() throws { try assertButtonDismisses(.confirmationDialog, button: "OK") }
    func testConfirmationDialogCancelButtonResetsIsPresented() throws {
        try assertButtonDismisses(.confirmationDialog, button: "Cancel")
    }

    private func assertButtonDismisses(_ kind: DialogKind, button title: String, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Presenter(probe: probe, kind: kind))
        defer {
            closeAll(root)
            close(window)
        }
        let dialog = try XCTUnwrap(presentations(in: root).first, "\(kind) not presented", line: line)
        let button = try XCTUnwrap(button(in: dialog, labelled: title), "no \(title) button", line: line)

        gtk_widget_activate(button)
        spin()

        XCTAssertEqual(probe.tapped, [title], "\(kind): action not run", line: line)
        XCTAssertTrue(presentations(in: root).isEmpty, "\(kind) still open", line: line)
        XCTAssertFalse(probe.shown.wrappedValue, "\(kind): isPresented not reset", line: line)

        probe.shown.wrappedValue = true
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "\(kind) not presented again", line: line)
    }
}

// MARK: - Fixtures

private enum DialogKind: CustomStringConvertible {
    case alert, confirmationDialog
    var description: String { self == .alert ? "alert" : "confirmationDialog" }
}

private final class Probe {
    var shown: Binding<Bool>!
    var tapped: [String] = []
}

private struct Presenter: View {
    let probe: Probe
    let kind: DialogKind
    @SwiftOpenUI.State var shown = true
    var body: some View {
        probe.shown = $shown
        let probe = probe
        let buttons = [
            AlertButton("OK") { probe.tapped.append("OK") },
            AlertButton("Cancel", role: .cancel) { probe.tapped.append("Cancel") },
        ]
        return content(buttons: buttons)
    }

    @SwiftOpenUI.ViewBuilder
    private func content(buttons: [AlertButton]) -> some View {
        switch kind {
        case .alert:
            Text("anchor").alert("Alert", isPresented: $shown, actions: buttons, message: "presented")
        case .confirmationDialog:
            Text("anchor").confirmationDialog("Dialog", isPresented: $shown, titleVisibility: .visible,
                                              actions: buttons, message: "presented")
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func presented<V: View>(_ view: V) throws -> (Widget, Widget) {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, 300)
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
    let end = Date().addingTimeInterval(0.4)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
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

private func shows(_ widget: Widget, _ text: String) -> Bool {
    var found = false
    walk(widget) { w in if labelText(w) == text { found = true } }
    return found
}

/// The open presentations showing "presented": visible toplevel windows
/// (sheet, cover, alert, dialog) and visible popovers in `root`.
private func presentations(in root: Widget) -> [Widget] {
    var found: [Widget] = []
    let toplevels = gtk_window_get_toplevels()
    for i in 0..<g_list_model_get_n_items(toplevels) {
        guard let item = g_list_model_get_item(toplevels, i) else { continue }
        let window = item.assumingMemoryBound(to: GtkWidget.self)
        // Not the test's own window (its popovers are in its tree).
        let ownWindow = gtk_widget_get_root(root).map { UnsafeMutableRawPointer($0) } == UnsafeMutableRawPointer(window)
        if !ownWindow, gtk_widget_get_visible(window) != 0, shows(window, "presented") { found.append(window) }
        g_object_unref(item)
    }
    walk(root) { w in
        if typeName(w) == "GtkPopover", gtk_widget_get_visible(w) != 0, shows(w, "presented") { found.append(w) }
    }
    return found
}

/// Close whatever a failed test left open.
private func closeAll(_ root: Widget) {
    for p in presentations(in: root) where typeName(p) != "GtkPopover" {
        gtk_window_destroy(windowPointer(p))
    }
    spin()
}

/// The button in `dialog` labelled `title`.
private func button(in dialog: Widget, labelled title: String) -> Widget? {
    var found: Widget?
    walk(dialog) { w in
        guard found == nil, typeName(w) == "GtkButton",
              let label = gtk_button_get_label(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkButton.self)),
              String(cString: label) == title else { return }
        found = w
    }
    return found
}
