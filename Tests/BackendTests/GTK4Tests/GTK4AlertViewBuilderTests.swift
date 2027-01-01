import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// The view-builder forms of `.alert` and `.confirmationDialog` on GTK4: the
/// dialog shows the builder's buttons with their roles and the message's
/// text, and a button runs its action, closes the dialog and resets
/// `isPresented`. Real mapped window.
final class GTK4AlertViewBuilderTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testAlertShowsBuilderButtonsAndMessage() throws {
        let state = PresentationState()
        let view = Text("anchor").alert("Delete Page?", isPresented: state.binding) {
            Button("Delete", role: .destructive) { state.actions.append("delete") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("presented")
        }
        let (window, root) = try presented(view)
        defer { closeDialogs(root); close(window) }

        let dialog = try XCTUnwrap(openDialogs(in: root).first, "alert not presented")
        XCTAssertEqual(buttons(in: dialog).map(\.label), ["Delete", "Cancel"])
        XCTAssertEqual(buttons(in: dialog).map(\.isDestructive), [true, false])

        let delete = try XCTUnwrap(buttons(in: dialog).first { $0.label == "Delete" })
        gtk_widget_activate(delete.widget)
        spin()

        XCTAssertEqual(state.actions, ["delete"])
        XCTAssertTrue(openDialogs(in: root).isEmpty, "alert still open after a button")
        XCTAssertFalse(state.isPresented, "a button resets isPresented")
    }

    func testAlertWithoutButtonsShowsOK() throws {
        let state = PresentationState()
        let view = Text("anchor").alert("Saved", isPresented: state.binding) {} message: { Text("presented") }
        let (window, root) = try presented(view)
        defer { closeDialogs(root); close(window) }

        let dialog = try XCTUnwrap(openDialogs(in: root).first, "alert not presented")
        XCTAssertEqual(buttons(in: dialog).map(\.label), ["OK"])
    }

    func testConfirmationDialogAddsCancel() throws {
        let state = PresentationState()
        let view = Text("anchor").confirmationDialog("Clear History?", isPresented: state.binding,
                                                     titleVisibility: .visible) {
            Button("Clear", role: .destructive) {}
        } message: {
            Text("presented")
        }
        let (window, root) = try presented(view)
        defer { closeDialogs(root); close(window) }

        let dialog = try XCTUnwrap(openDialogs(in: root).first, "dialog not presented")
        XCTAssertEqual(Set(buttons(in: dialog).map(\.label)), ["Clear", "Cancel"])
    }
}

// MARK: - Fixtures

private final class PresentationState {
    var isPresented = true
    var actions: [String] = []
    var binding: Binding<Bool> {
        Binding(get: { self.isPresented }, set: { self.isPresented = $0 })
    }
}

private struct DialogButton {
    let widget: Widget
    let label: String
    let isDestructive: Bool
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

private func shows(_ widget: Widget, _ text: String) -> Bool {
    var found = false
    walk(widget) { w in
        if gtk_swift_is_label(w) != 0, let t = gtk_label_get_text(OpaquePointer(w)), String(cString: t) == text {
            found = true
        }
    }
    return found
}

/// Visible toplevel windows other than the test's own that show "presented".
private func openDialogs(in root: Widget) -> [Widget] {
    var found: [Widget] = []
    let toplevels = gtk_window_get_toplevels()
    for i in 0..<g_list_model_get_n_items(toplevels) {
        guard let item = g_list_model_get_item(toplevels, i) else { continue }
        let window = item.assumingMemoryBound(to: GtkWidget.self)
        let ownWindow = gtk_widget_get_root(root).map { UnsafeMutableRawPointer($0) } == UnsafeMutableRawPointer(window)
        if !ownWindow, gtk_widget_get_visible(window) != 0, shows(window, "presented") { found.append(window) }
        g_object_unref(item)
    }
    return found
}

/// The labelled buttons in `dialog`, in tree order.
private func buttons(in dialog: Widget) -> [DialogButton] {
    var found: [DialogButton] = []
    walk(dialog) { w in
        let button = UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkButton.self)
        guard String(cString: g_type_name(gtk_swift_get_widget_type(w))) == "GtkButton",
              let label = gtk_button_get_label(button) else { return }
        found.append(DialogButton(widget: w, label: String(cString: label),
                                  isDestructive: gtk_widget_has_css_class(w, "destructive-action") != 0))
    }
    return found
}

private func closeDialogs(_ root: Widget) {
    for dialog in openDialogs(in: root) {
        gtk_window_destroy(windowPointer(dialog))
    }
    spin()
}
