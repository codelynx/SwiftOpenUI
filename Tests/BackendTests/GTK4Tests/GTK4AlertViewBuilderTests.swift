import XCTest
import Foundation
import Observation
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

    func testButtonsInACustomViewAreShown() throws {
        struct DeleteButton: View {
            var body: some View { Button("Delete", role: .destructive) {} }
        }
        let state = PresentationState()
        let view = Text("anchor").alert("Delete?", isPresented: state.binding) {
            DeleteButton()
            Button("Cancel", role: .cancel) {}
        } message: { Text("presented") }
        let (window, root) = try presented(view)
        defer { closeDialogs(root); close(window) }

        let dialog = try XCTUnwrap(openDialogs(in: root).first, "alert not presented")
        XCTAssertEqual(Set(buttons(in: dialog).map(\.label)), ["Delete", "Cancel"])
    }

    func testAlertTextFieldsShowAndWriteTheirBindings() throws {
        let state = PresentationState()
        var title = "Lesson 1"
        var password = ""
        var renamedTo: String?
        let view = Text("anchor").alert("Rename", isPresented: state.binding) {
            TextField("Title", text: Binding(get: { title }, set: { title = $0 }))
            SecureField("Password", text: Binding(get: { password }, set: { password = $0 }))
            Button("Rename") { renamedTo = title }
        } message: {
            Text("presented")
        }
        let (window, root) = try presented(view)
        defer { closeDialogs(root); close(window) }

        let dialog = try XCTUnwrap(openDialogs(in: root).first, "alert not presented")
        let fields = editables(in: dialog)
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields.map(\.text), ["Lesson 1", ""])
        XCTAssertEqual(fields.map(\.isPassword), [false, true])

        gtk_editable_set_text(OpaquePointer(fields[0].widget), "Lesson 2")
        gtk_editable_set_text(OpaquePointer(fields[1].widget), "secret")
        XCTAssertEqual(title, "Lesson 2")
        XCTAssertEqual(password, "secret")

        let rename = try XCTUnwrap(buttons(in: dialog).first { $0.label == "Rename" })
        gtk_widget_activate(rename.widget)
        spin()
        XCTAssertEqual(renamedTo, "Lesson 2")
    }

    func testAlertTextFieldsAreKeptAcrossUpdatesAndTakeTheFocus() throws {
        let (window, _) = try presented(Text("anchor"))
        defer { close(window) }
        var first = "", second = "", replaced = ""
        var renamed = 0
        func content(_ text: Binding<String>, title: String = "Title") -> GTKDialog.Content {
            GTKDialog.Content(title: "Rename", message: "presented",
                              buttons: [AlertButton("Rename") { renamed += 1 }, AlertButton("Cancel", role: .cancel)],
                              isPresented: .constant(true),
                              textFields: [AlertTextField(title, text: text),
                                           AlertTextField("Password", text: Binding(get: { second }, set: { second = $0 }),
                                                          isSecure: true)])
        }
        let dialog = GTKDialog(.alert, content(Binding(get: { first }, set: { first = $0 })))
        let dialogWindow = dialog.makeWindow(transientFor: windowPointer(window))
        GTKDialog.present(dialogWindow)
        dialog.focusFirstField()
        defer { dialog.close(); spin() }
        spin()
        let root = UnsafeMutableRawPointer(dialogWindow).assumingMemoryBound(to: GtkWidget.self)

        let before = editables(in: root)
        XCTAssertEqual(before.count, 2)
        // GTK gives the focus to the entry's text widget inside it.
        let focus = try XCTUnwrap(gtk_window_get_focus(dialogWindow), "nothing has the focus")
        XCTAssertTrue(focus == before[0].widget || gtk_widget_is_ancestor(focus, before[0].widget) != 0,
                      "the first field has the focus")

        gtk_editable_set_text(OpaquePointer(before[0].widget), "typed")
        XCTAssertEqual(first, "typed")

        // A rebuild hands over new bindings and a new placeholder.
        dialog.update(content(Binding(get: { replaced.isEmpty ? "typed" : replaced }, set: { replaced = $0 }),
                              title: "New Title"))
        let after = editables(in: root)
        XCTAssertEqual(after.map(\.widget), before.map(\.widget), "the same kinds keep their entries")
        XCTAssertEqual(after.map(\.text), ["typed", ""])
        gtk_editable_set_text(OpaquePointer(after[0].widget), "again")
        XCTAssertEqual(replaced, "again", "typing goes to the current binding")
        XCTAssertEqual(first, "typed")

        // Return in a field presses the default button. Return activates the
        // entry's text widget, which emits the entry's "activate".
        let text = try XCTUnwrap(gtk_editable_get_delegate(OpaquePointer(after[1].widget)))
        emitActivate(UnsafeMutableRawPointer(text).assumingMemoryBound(to: GtkWidget.self))
        spin()
        XCTAssertEqual(renamed, 1)
    }

    /// What is typed can add a button or a field, and the app can change it.
    func testTypingGoesOnWhileTheAlertChanges() throws {
        let (window, _) = try presented(Text("anchor"))
        defer { close(window) }
        var name = "", written: [String] = []
        func content(buttons: [String] = ["Cancel"], secure: [Bool] = [false]) -> GTKDialog.Content {
            GTKDialog.Content(title: "Rename", message: "presented", buttons: buttons.map { AlertButton($0) },
                              isPresented: .constant(true),
                              textFields: secure.map { isSecure in
                                  AlertTextField("Title", text: Binding(get: { name }, set: { name = $0; written.append($0) }),
                                                 isSecure: isSecure)
                              })
        }
        let dialog = GTKDialog(.alert, content())
        let dialogWindow = dialog.makeWindow(transientFor: windowPointer(window))
        GTKDialog.present(dialogWindow)
        dialog.focusFirstField()
        defer { dialog.close(); spin() }
        spin()
        let root = UnsafeMutableRawPointer(dialogWindow).assumingMemoryBound(to: GtkWidget.self)
        let field = try XCTUnwrap(editables(in: root).first).widget
        let focus = try XCTUnwrap(gtk_window_get_focus(dialogWindow))

        var position: gint = 0
        gtk_editable_insert_text(OpaquePointer(field), "abcd", -1, &position)
        gtk_editable_set_position(OpaquePointer(field), 2)
        dialog.update(content(buttons: ["Cancel", "Rename"]))
        XCTAssertEqual(buttons(in: root).map(\.label), ["Cancel", "Rename"])
        XCTAssertEqual(gtk_window_get_focus(dialogWindow), focus, "a button was added")
        dialog.update(content(buttons: ["Cancel"], secure: [false, true]))
        XCTAssertEqual(editables(in: root).map(\.isPassword), [false, true])
        XCTAssertEqual(editables(in: root).first?.widget, field)
        XCTAssertEqual(gtk_window_get_focus(dialogWindow), focus, "a field was added")
        XCTAssertEqual(gtk_editable_get_position(OpaquePointer(field)), 2)

        written = []
        name = "ABC"
        dialog.update(content())
        XCTAssertEqual(editables(in: root).map(\.text), ["ABC"])
        XCTAssertEqual(written, [], "the app's own change was written back")
        XCTAssertEqual(gtk_editable_get_position(OpaquePointer(field)), 2)
        name = ""
        dialog.update(content())
        XCTAssertEqual(gtk_editable_get_position(OpaquePointer(field)), 0)
        XCTAssertEqual(gtk_window_get_focus(dialogWindow), focus)
    }

    /// Only the field reads the model.
    func testTextFieldFollowsAnObservableModel() throws {
        let model = NameModel()
        let (window, root) = try presented(RenameView(model: model))
        defer { closeDialogs(root); close(window) }
        let dialog = try XCTUnwrap(openDialogs(in: root).first, "alert not presented")
        XCTAssertEqual(editables(in: dialog).map(\.text), ["first"])

        for name in ["second", "third"] {
            model.name = name
            spin()
            XCTAssertEqual(editables(in: dialog).map(\.text), [name])
        }
        XCTAssertEqual(openDialogs(in: root), [dialog], "reopened")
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

@Observable private final class NameModel { var name = "first" }

private struct RenameView: View {
    let model: NameModel
    @State private var isPresented = true
    var body: some View {
        Text("anchor").alert("Rename", isPresented: $isPresented) {
            TextField("Title", text: Binding(get: { model.name }, set: { model.name = $0 }))
        } message: {
            Text("presented")
        }
    }
}

private struct DialogField {
    let widget: Widget
    let text: String
    let isPassword: Bool
}

/// The GtkEntry and GtkPasswordEntry widgets in `dialog`, in tree order.
private func editables(in dialog: Widget) -> [DialogField] {
    var found: [DialogField] = []
    walk(dialog) { w in
        let type = String(cString: g_type_name(gtk_swift_get_widget_type(w)))
        guard type == "GtkEntry" || type == "GtkPasswordEntry" else { return }
        found.append(DialogField(widget: w, text: String(cString: gtk_editable_get_text(OpaquePointer(w))!),
                                 isPassword: type == "GtkPasswordEntry"))
    }
    return found
}

/// Emit `activate` on `widget`, as Return in a text widget does.
private func emitActivate(_ widget: Widget) {
    let type = gtk_swift_get_widget_type(widget)
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(widget))
    g_signal_emitv(&value, g_signal_lookup("activate", type), 0, nil)
    g_value_unset(&value)
}

private func closeDialogs(_ root: Widget) {
    for dialog in openDialogs(in: root) {
        gtk_window_destroy(windowPointer(dialog))
    }
    spin()
}
