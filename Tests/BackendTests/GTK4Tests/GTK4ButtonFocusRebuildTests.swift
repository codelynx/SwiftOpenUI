import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

// A focused button keeps keyboard focus across a full rebuild (#286), as on
// Win32: it is found again by its label and its position among the buttons
// with that label. With no match, nothing is focused (not the window's
// first field). A @FocusState change still moves focus to its field (#276).
// Real mapped window.

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private enum Field: Hashable { case name }

/// Hands the view's bindings to the test, as a button action would use them.
private final class ButtonProbe {
    var field: FocusState<Field?>!
    var version: Binding<Int>!
    var showSave: Binding<Bool>!
    var bodyCount = 0
}

private struct ButtonsView: View {
    let probe: ButtonProbe
    @FocusState private var focusedField: Field?
    @State private var name = ""
    @State private var version = 0
    @State private var showSave = true
    var body: some View {
        let _ = {
            probe.field = $focusedField; probe.version = $version
            probe.showSave = $showSave; probe.bodyCount += 1
        }()
        VStack {
            TextField("Name", text: $name).focused($focusedField, equals: .name)
            Text("Active: \(focusedField.map { "\($0)" } ?? "none")")
            // A structural change: a full rebuild, not the narrow text path.
            if version % 2 == 1 { Divider() }
            Button("Open") {}
            Button("Same") {}
            Button("Same") {}
            if showSave { Button("Save") {} }
        }
    }
}

final class GTK4ButtonFocusRebuildTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    /// Tab to a button, press it, the view rebuilds: the new button with
    /// that label has focus.
    func testFocusedButtonKeepsFocusAcrossARebuild() throws {
        let p = ButtonProbe()
        try withWindow(ButtonsView(probe: p)) { root in
            let open = try XCTUnwrap(buttons("Open", in: root).first)
            gtk_widget_grab_focus(open)
            mark(open)
            spin()

            p.version.wrappedValue += 1
            spin()
            let rebuilt = try XCTUnwrap(buttons("Open", in: root).first)
            XCTAssertFalse(isMarked(rebuilt), "no full rebuild")
            XCTAssertEqual(focus(of: root), rebuilt, "the button lost focus")
            XCTAssertFalse(entries(in: root).contains(where: hasFocus))
        }
    }

    /// Of two buttons with the same label, the second had focus: the second
    /// has it after the rebuild.
    func testTheSecondOfTwoSameLabelButtonsKeepsFocus() throws {
        let p = ButtonProbe()
        try withWindow(ButtonsView(probe: p)) { root in
            let same = buttons("Same", in: root)
            XCTAssertEqual(same.count, 2)
            gtk_widget_grab_focus(same[1])
            same.forEach(mark)
            spin()

            p.version.wrappedValue += 1
            spin()
            let rebuilt = buttons("Same", in: root)
            XCTAssertEqual(rebuilt.count, 2)
            XCTAssertFalse(rebuilt.contains(where: isMarked), "no full rebuild")
            XCTAssertEqual(focus(of: root), rebuilt[1], "focus isn't on the second Same button")
        }
    }

    /// The focused button is gone after the rebuild: nothing has focus, not
    /// the window's first field.
    func testWhenTheFocusedButtonIsGoneNothingIsFocused() throws {
        let p = ButtonProbe()
        try withWindow(ButtonsView(probe: p)) { root in
            gtk_widget_grab_focus(try XCTUnwrap(buttons("Save", in: root).first))
            spin()

            p.showSave.wrappedValue = false
            spin()
            XCTAssertTrue(buttons("Save", in: root).isEmpty)
            XCTAssertNil(focus(of: root), "focus went somewhere")
            XCTAssertFalse(entries(in: root).contains(where: hasFocus), "focus moved into a field")
            XCTAssertNil(p.field.wrappedValue)
        }
    }

    /// A button's action sets @FocusState: focus moves to the field, not
    /// back to the button, and the view settles (no rebuild loop).
    func testAFocusStateChangeStillMovesFocusToTheField() throws {
        let p = ButtonProbe()
        try withWindow(ButtonsView(probe: p)) { root in
            gtk_widget_grab_focus(try XCTUnwrap(buttons("Open", in: root).first))
            spin()

            p.field.wrappedValue = .name
            p.version.wrappedValue += 1
            spin()
            let name = try XCTUnwrap(entries(in: root).first)
            XCTAssertTrue(hasFocus(name), "the field didn't get focus")
            XCTAssertEqual(p.field.wrappedValue, .name)
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: name")

            let settled = p.bodyCount
            spin(0.5)
            XCTAssertEqual(p.bodyCount, settled, "rebuilt while idle")
        }
    }
}

// MARK: - Helpers

private func typeName(_ w: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(w)))
}

private func walk(_ w: Widget, _ visit: (Widget) -> Void) {
    visit(w)
    var child = gtk_widget_get_first_child(w)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func entries(in root: Widget) -> [Widget] {
    var found: [Widget] = []
    walk(root) { if typeName($0) == "GtkEntry" { found.append($0) } }
    return found
}

private func hasFocus(_ widget: Widget) -> Bool {
    var focused = false
    walk(widget) { if gtk_widget_has_focus($0) != 0 { focused = true } }
    return focused
}

/// The window's focus widget.
private func focus(of root: Widget) -> Widget? {
    guard let window = gtk_widget_get_root(root) else { return nil }
    return gtk_root_get_focus(window)
}

private func labelText(in root: Widget, prefix: String) -> String {
    var found = "?"
    walk(root) {
        if found == "?", gtk_swift_is_label($0) != 0, let t = gtk_label_get_text(OpaquePointer($0)) {
            let s = String(cString: t)
            if s.hasPrefix(prefix) { found = s }
        }
    }
    return found
}

/// The buttons labelled `title`, in tree order.
private func buttons(_ title: String, in root: Widget) -> [Widget] {
    var found: [Widget] = []
    walk(root) {
        if typeName($0) == "GtkButton", labelText(in: $0, prefix: title) == title { found.append($0) }
    }
    return found
}

private let markKey = "gtk4-button-focus-test-mark"

private func mark(_ w: Widget) {
    g_object_set_data(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GObject.self), markKey,
                      UnsafeMutableRawPointer(bitPattern: 1))
}

private func isMarked(_ w: Widget) -> Bool {
    g_object_get_data(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GObject.self), markKey) != nil
}

private func withWindow<V: View>(_ view: V, _ body: (Widget) throws -> Void) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 400, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    defer {
        gtk_window_destroy(windowPointer(window))
        spin()
    }
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        throw XCTSkip("window never allocated (no compositor?)")
    }
    spin()
    try body(content)
}

/// Runs the main loop for `seconds`, bounded by time between iterations
/// too, so a rebuild loop ends the spin instead of hanging the test.
private func spin(_ seconds: TimeInterval = 0.3) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        while Date() < end, g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}
