import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #249: a rebuild keeps an IME composition, as in SwiftUI. While a text
/// input has preedit text, a full rebuild of its containing hosts waits, and
/// runs once when the composition ends (preedit cleared, focus lost, or the
/// widget destroyed). Preedit is driven with "preedit-changed", as an input
/// method emits it. Real mapped window.
final class GTK4IMECompositionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: Every text input has the guard

    func testEveryTextInputHasGuard() throws {
        for kind in InputKind.allCases {
            try withWindow(Rebuilding(probe: Probe(), kind: kind)) { root in
                let input = try XCTUnwrap(imeTarget(in: root), "\(kind): no text input")
                XCTAssertNotNil(gtkIMECompositionGuard(of: input), "\(kind): no IME guard")
            }
        }
    }

    // MARK: A full rebuild waits, then runs once

    func testFullRebuildWaitsWhileComposing() throws {
        for kind in InputKind.allCases {
            let probe = Probe()
            try withWindow(Rebuilding(probe: probe, kind: kind)) { root in
                let input = try XCTUnwrap(imeTarget(in: root))
                mark(input)
                // Any number of starts make one composition.
                emitPreedit(input, "竹")
                emitPreedit(input, "牛")
                emitPreedit(input, "我")
                XCTAssertTrue(gtkIsComposing(input), "\(kind): not composing")

                // Structural changes: each would need a full rebuild.
                probe.version.wrappedValue = 1
                spin()
                probe.version.wrappedValue = 2
                spin()
                XCTAssertTrue(isMarked(try XCTUnwrap(imeTarget(in: root))),
                              "\(kind): the composing input was recreated")
                if kind == .searchable {
                    // The searchable's content is a subtree the narrow path
                    // replaces in place, keeping the search field: nothing
                    // needs to wait.
                    XCTAssertNotNil(label("v2", in: root), "searchable: content not updated in place")
                    emitPreedit(input, "")
                    spin()
                    XCTAssertTrue(isMarked(try XCTUnwrap(imeTarget(in: root))), "searchable: field recreated")
                    return
                }
                XCTAssertNotNil(label("v0", in: root), "\(kind): rebuilt while composing")

                // One end balances the starts: the deferred rebuild runs.
                emitPreedit(input, "")
                spin()
                let rebuilt = try XCTUnwrap(imeTarget(in: root))
                XCTAssertFalse(isMarked(rebuilt), "\(kind): no rebuild after the composition")
                XCTAssertNotNil(label("v2", in: root), "\(kind): the rebuild doesn't show the latest state")

                // Once: nothing else is pending.
                mark(rebuilt)
                spin()
                XCTAssertTrue(isMarked(try XCTUnwrap(imeTarget(in: root))), "\(kind): rebuilt more than once")
            }
        }
    }

    /// Without a composition, the same change rebuilds at once (the guard
    /// doesn't hold rebuilds back on its own).
    func testRebuildsWhenNotComposing() throws {
        let probe = Probe()
        try withWindow(Rebuilding(probe: probe, kind: .textField)) { root in
            let input = try XCTUnwrap(imeTarget(in: root))
            mark(input)
            emitPreedit(input, "我")
            emitPreedit(input, "")
            probe.version.wrappedValue = 1
            spin()
            XCTAssertFalse(isMarked(try XCTUnwrap(imeTarget(in: root))))
            XCTAssertNotNil(label("v1", in: root))
        }
    }

    // MARK: Focus loss and destroy end the composition

    func testFocusLeaveEndsComposition() throws {
        let probe = Probe()
        try withWindow(Rebuilding(probe: probe, kind: .textField, second: true)) { root in
            let input = try XCTUnwrap(imeTarget(in: root))
            // The rebuild can free `input`.
            let guardState = try XCTUnwrap(gtkIMECompositionGuard(of: input))
            XCTAssertNotEqual(gtk_widget_grab_focus(input), 0)
            spin()
            emitPreedit(input, "我")
            XCTAssertTrue(guardState.isComposing)
            probe.version.wrappedValue = 1
            spin()
            XCTAssertNotNil(label("v0", in: root), "rebuilt while composing")

            let other = try XCTUnwrap(imeTargets(in: root).last)
            XCTAssertNotEqual(other, input)
            XCTAssertNotEqual(gtk_widget_grab_focus(other), 0)
            spin()
            XCTAssertFalse(guardState.isComposing, "focus loss didn't end the composition")
            XCTAssertNotNil(label("v1", in: root), "no rebuild after focus loss")
        }
    }

    func testDestroyEndsComposition() throws {
        let probe = Probe()
        try withWindow(Rebuilding(probe: probe, kind: .textField)) { root in
            let input = try XCTUnwrap(imeTarget(in: root))
            let guardState = try XCTUnwrap(gtkIMECompositionGuard(of: input))
            emitPreedit(input, "我")
            XCTAssertFalse(guardState.hosts.isEmpty, "the composition began on no host")
            probe.version.wrappedValue = 1
            spin()
            XCTAssertNotNil(label("v0", in: root), "rebuilt while composing")

            // Take the entry out from under the host, as a window closing
            // or an outside container would: it's destroyed while composing.
            let entry = try XCTUnwrap(gtk_widget_get_parent(input))
            gtk_widget_unparent(entry)
            spin()
            XCTAssertFalse(guardState.isComposing, "destroy didn't end the composition")
            XCTAssertTrue(guardState.hosts.isEmpty)
            XCTAssertNotNil(label("v1", in: root), "no rebuild after the composing input was destroyed")
        }
    }

    // MARK: In-place updates still apply during an interaction

    /// A text change the narrow path can apply isn't held back: the label
    /// is updated in place while the host is in an interaction.
    func testInPlaceUpdateDuringInteraction() throws {
        let probe = Probe()
        try withWindow(TextOnly(probe: probe)) { root in
            let before = try XCTUnwrap(labelWidget("v0", in: root))
            let hosts = GTKViewHost.containingHosts(of: before)
            XCTAssertFalse(hosts.isEmpty)
            hosts.forEach { $0.beginInteractiveUpdate() }
            defer { hosts.forEach { $0.endInteractiveUpdate() } }
            probe.version.wrappedValue = 1
            spin()
            let after = try XCTUnwrap(labelWidget("v1", in: root), "the label wasn't updated")
            XCTAssertEqual(after, before, "updated by a full rebuild, not in place")
        }
    }
}

// MARK: - Fixtures

private enum InputKind: CaseIterable {
    case textField, secureField, textEditor, searchable
}

private final class Probe {
    var version: Binding<Int>!
}

private struct Rebuilding: View {
    let probe: Probe
    let kind: InputKind
    var second = false
    @SwiftOpenUI.State var version = 0
    @SwiftOpenUI.State var text = ""
    @SwiftOpenUI.State var other = ""

    var body: some View {
        probe.version = $version
        let version = version
        return content(version)
    }

    @ViewBuilder
    private func content(_ version: Int) -> some View {
        switch kind {
        case .textField: stack(version) { TextField("field", text: $text) }
        case .secureField: stack(version) { SecureField("secret", text: $text) }
        case .textEditor: stack(version) { TextEditor(text: $text) }
        case .searchable: stack(version) { Text("list") }.searchable(text: $text)
        }
    }

    private func stack<C: View>(_ version: Int, @ViewBuilder input: () -> C) -> some View {
        VStack {
            Text("v\(version)")
            // A structural change: the narrow path can't apply it.
            if version % 2 == 0 { Text("even") }
            input()
            if second { TextField("other", text: $other) }
        }
    }
}

private struct TextOnly: View {
    let probe: Probe
    @SwiftOpenUI.State var version = 0
    var body: some View {
        probe.version = $version
        let version = version
        return VStack { Text("v\(version)") }
    }
}

// MARK: - Widget helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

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

/// The widgets that own an input method: GtkText (inside an entry) and
/// GtkTextView, in tree order.
private func imeTargets(in root: Widget) -> [Widget] {
    var found: [Widget] = []
    walk(root) { if ["GtkText", "GtkTextView"].contains(typeName($0)) { found.append($0) } }
    return found
}

private func imeTarget(in root: Widget) -> Widget? { imeTargets(in: root).first }

private func labelWidget(_ text: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) {
        if found == nil, gtk_swift_is_label($0) != 0, let t = gtk_label_get_text(OpaquePointer($0)),
           String(cString: t) == text { found = $0 }
    }
    return found
}

private func label(_ text: String, in root: Widget) -> Widget? { labelWidget(text, in: root) }

private let markKey = "gtk4-ime-test-mark"

private func mark(_ w: Widget) {
    g_object_set_data(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GObject.self), markKey,
                      UnsafeMutableRawPointer(bitPattern: 1))
}

private func isMarked(_ w: Widget) -> Bool {
    g_object_get_data(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GObject.self), markKey) != nil
}

/// Emit "preedit-changed" on a GtkText or GtkTextView, as an input method does.
private func emitPreedit(_ widget: Widget, _ preedit: String) {
    let type = gtk_swift_get_widget_type(widget)
    let id = g_signal_lookup("preedit-changed", type)
    XCTAssertNotEqual(id, 0, "no preedit-changed on \(typeName(widget))")
    var values = [GValue](repeating: GValue(), count: 2)
    values.withUnsafeMutableBufferPointer { v in
        g_value_init(&v[0], type)
        g_value_set_object(&v[0], gpointer(widget))
        g_value_init(&v[1], GType(16 << 2)) // G_TYPE_STRING
        g_value_set_string(&v[1], preedit)
        g_signal_emitv(v.baseAddress, id, 0, nil)
        for i in v.indices { g_value_unset(&v[i]) }
    }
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

private func spin() {
    let end = Date().addingTimeInterval(0.3)
    while Date() < end {
        while g_main_context_iteration(nil, 0) != 0 {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
}
