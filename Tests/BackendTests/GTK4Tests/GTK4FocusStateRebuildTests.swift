import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

// @FocusState changes reach the view (#276), as in SwiftUI. Setting focus
// from code (a button) rebuilds the view; a full rebuild replaces the focused
// entry, and its focus loss must not clear the state while the new body is
// built; a focus change from an event (a click, Tab, a widget taking focus)
// rebuilds too, once, without looping. Real mapped window.

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private enum Field: Hashable { case name, email }

/// Hands the view's focus bindings to the test, as a button action would use them.
private final class FocusProbe {
    var field: FocusState<Field?>!
    var flag: FocusState<Bool>!
    var showEmail: Binding<Bool>!
    var version: Binding<Int>!
    var bodyCount = 0
    /// The enum focus value each body evaluation saw.
    var seen: [Field?] = []
}

private struct FocusLabelsView: View {
    let probe: FocusProbe
    @FocusState private var focusedField: Field?
    @FocusState private var isFocused: Bool
    @State private var name = ""
    @State private var email = ""
    @State private var other = ""
    @State private var showEmail = true
    @State private var version = 0
    var body: some View {
        let _ = {
            probe.field = $focusedField; probe.flag = $isFocused
            probe.showEmail = $showEmail; probe.version = $version
            probe.bodyCount += 1
            probe.seen.append(focusedField)
        }()
        VStack {
            TextField("Name", text: $name).focused($focusedField, equals: .name)
            if showEmail {
                TextField("Email", text: $email).focused($focusedField, equals: .email)
            }
            Text("Active: \(focusedField.map { "\($0)" } ?? "none")")
            TextField("Other", text: $other).focused($isFocused)
            Text("Focused: \(isFocused ? "YES" : "NO")")
            // A structural change: a full rebuild, not the narrow text path.
            if version % 2 == 1 { Divider() }
            Button("Plain") {}
        }
    }
}

/// One field that can go away, with nothing to restore focus to after it.
private struct LoneFieldView: View {
    let probe: FocusProbe
    @FocusState private var focusedField: Field?
    @State private var email = ""
    @State private var showEmail = true
    var body: some View {
        let _ = { probe.field = $focusedField; probe.showEmail = $showEmail; probe.bodyCount += 1 }()
        VStack {
            if showEmail {
                TextField("Email", text: $email).focused($focusedField, equals: .email)
            }
            Text("Active: \(focusedField.map { "\($0)" } ?? "none")")
            Button("Plain") {}
        }
    }
}

final class GTK4FocusStateRebuildTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: Focus set from code (cause 1)

    func testEnumFocusSetFromCodeReachesTheView() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            p.field.wrappedValue = .email
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")
            XCTAssertTrue(hasFocus(entries(in: root)[1]))
            p.field.wrappedValue = nil
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")
            XCTAssertFalse(entries(in: root).contains(where: hasFocus), "nil resigns focus")
        }
    }

    func testBoolFocusSetFromCodeReachesTheView() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            p.flag.wrappedValue = true
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: YES")
            p.flag.wrappedValue = false
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: NO")
            XCTAssertFalse(p.flag.wrappedValue)
        }
    }

    // MARK: A full rebuild replaces the focused entry (cause 2)

    func testFullRebuildKeepsTheFocusedFieldsState() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            p.field.wrappedValue = .name
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: name")
            let before = entries(in: root)[0]
            mark(before)

            // A structural change rebuilds and replaces the focused entry.
            p.seen = []
            p.version.wrappedValue += 1
            spin()
            XCTAssertFalse(p.seen.isEmpty)
            XCTAssertFalse(p.seen.contains(where: { $0 == nil }),
                           "a body was built with the focus state cleared: \(p.seen)")
            let after = entries(in: root)[0]
            XCTAssertFalse(isMarked(after), "expected a full rebuild")
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: name",
                           "the body is built while the focus state is still set")
            XCTAssertEqual(p.field.wrappedValue, .name, "focus restore keeps it set")
            XCTAssertTrue(hasFocus(after), "focus restored to the new entry")
        }
    }

    func testRemovingTheFocusedFieldClearsItsState() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            p.field.wrappedValue = .email
            spin()
            XCTAssertEqual(p.field.wrappedValue, .email)

            p.showEmail.wrappedValue = false
            spin()
            XCTAssertNil(p.field.wrappedValue, "the focused field is gone, so nothing is focused")
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")
        }
    }

    /// The focused field goes away and no input takes its place: the state
    /// clears and the view shows it.
    func testRemovingTheOnlyFocusedFieldClearsItsState() throws {
        let p = FocusProbe()
        try withWindow(LoneFieldView(probe: p)) { root in
            p.field.wrappedValue = .email
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")

            p.showEmail.wrappedValue = false
            spin()
            XCTAssertTrue(entries(in: root).isEmpty)
            XCTAssertNil(p.field.wrappedValue, "the focused field is gone, so nothing is focused")
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")
        }
    }

    // MARK: Focus events (cause 3)

    func testFocusFromAnEventReachesTheView() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            gtk_widget_grab_focus(entries(in: root)[1])   // Email, as a click would focus it
            spin()
            XCTAssertEqual(p.field.wrappedValue, .email)
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")

            gtk_widget_grab_focus(entries(in: root)[2])   // the Bool field, as Tab would
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: YES")

            gtk_widget_grab_focus(try XCTUnwrap(button("Plain", in: root)))  // focus leaves the fields
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: NO")
            XCTAssertFalse(p.flag.wrappedValue)
        }
    }

    /// A focus event that leads to a full rebuild: the rebuild's own focus
    /// changes (teardown, restore) must not rebuild again.
    func testAFocusEventRebuildsOnceWithoutLooping() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            // What one full rebuild costs in body evaluations.
            var start = p.bodyCount
            p.version.wrappedValue += 1
            spin(0.5)
            let oneRebuild = p.bodyCount - start
            XCTAssertGreaterThan(oneRebuild, 0)
            XCTAssertLessThanOrEqual(oneRebuild, 5, "an ordinary rebuild looped")

            // Odd version: every rebuild is full while the label text changes.
            start = p.bodyCount
            gtk_widget_grab_focus(entries(in: root)[1])
            spin(0.5)
            XCTAssertEqual(p.field.wrappedValue, .email)
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")
            XCTAssertLessThanOrEqual(p.bodyCount - start, oneRebuild,
                                     "the rebuild restores focus to the new entry; that must not rebuild again")
            start = p.bodyCount
            spin(0.3)
            XCTAssertEqual(p.bodyCount, start, "still rebuilding while idle")

            // Same for a focus event that the narrow path applies.
            start = p.bodyCount
            gtk_widget_grab_focus(entries(in: root)[0])
            spin(0.5)
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: name")
            XCTAssertLessThanOrEqual(p.bodyCount - start, oneRebuild)
        }
    }

    /// A focus change made by a full rebuild whose focus restore lands on a
    /// different field (restore goes by index) is a real change: it shows.
    func testRestoreOntoADifferentFieldShows() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            gtk_widget_grab_focus(entries(in: root)[2])   // the Bool field, index 2
            spin()
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: YES")

            // Email goes away: index 2 is gone, the Bool field becomes index 1.
            p.showEmail.wrappedValue = false
            spin()
            XCTAssertEqual(p.flag.wrappedValue, hasFocus(entries(in: root)[1]))
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"),
                           p.flag.wrappedValue ? "Focused: YES" : "Focused: NO")
        }
    }

    /// A full rebuild that replaces a focused button (GTK buttons take focus
    /// on click) doesn't hand focus to a field: "Unfocus" stays unfocused.
    func testRebuildReplacingAFocusedButtonDoesntFocusAField() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            gtk_widget_grab_focus(entries(in: root)[2])
            spin()
            XCTAssertTrue(p.flag.wrappedValue)

            // The press on a button moves focus to it, then its action runs.
            gtk_widget_grab_focus(try XCTUnwrap(button("Plain", in: root)))
            p.flag.wrappedValue = false
            p.version.wrappedValue += 1   // and the view changes structure
            spin()
            XCTAssertFalse(entries(in: root).contains(where: hasFocus), "focus moved into a field")
            XCTAssertFalse(p.flag.wrappedValue)
            XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: NO")
        }
    }

    // MARK: A pointer press isn't cut short

    /// While the pointer button that moved focus is down, a focus event's
    /// full rebuild waits for the release, so the pressed widget survives to
    /// get its release (a button's click). The press is simulated through
    /// the state the window's press tracker keeps.
    func testFocusEventRebuildWaitsForPointerRelease() throws {
        let p = FocusProbe()
        try withWindow(FocusLabelsView(probe: p)) { root in
            p.version.wrappedValue += 1   // odd: the label change needs a full rebuild
            spin()
            let plain = try XCTUnwrap(button("Plain", in: root))
            mark(plain)

            gtkPointerPressed = true
            defer { gtkPointerPressed = false }
            gtk_widget_grab_focus(entries(in: root)[1])
            spin()
            XCTAssertEqual(p.field.wrappedValue, .email)
            XCTAssertTrue(isMarked(try XCTUnwrap(button("Plain", in: root))),
                          "rebuilt while the pointer button was down")

            gtkPointerReleased()
            spin()
            XCTAssertFalse(isMarked(try XCTUnwrap(button("Plain", in: root))), "no rebuild after the release")
            XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")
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

private func hasFocus(_ entry: Widget) -> Bool {
    var focused = false
    walk(entry) { if gtk_widget_has_focus($0) != 0 { focused = true } }
    return focused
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

private func button(_ title: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) {
        if found == nil, typeName($0) == "GtkButton", labelText(in: $0, prefix: title) == title { found = $0 }
    }
    return found
}

private let markKey = "gtk4-focus-test-mark"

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

/// Runs the main loop for `seconds`. Bounded by time between iterations
/// too, so a rebuild loop (each rebuild scheduling the next) ends the spin
/// instead of hanging the test.
private func spin(_ seconds: TimeInterval = 0.3) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        while Date() < end, g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}

