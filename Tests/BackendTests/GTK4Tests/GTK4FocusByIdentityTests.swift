import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

// #291: after a full rebuild, the focus and each text input's selection go
// back to the input of the same view (its identity in the pass), not to the
// input at the same depth-first index. When the focused view is gone,
// nothing is focused. #330: a reorder of same-label buttons isn't applied
// in place by the narrow path, so the focus follows the element.
// Real mapped window.

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private final class Probe {
    var showFirst: Binding<Bool>?
    var showB: Binding<Bool>?
    var order: Binding<[Int]>?
    var tick: Binding<Int>?
    var clicked: [Int] = []
}

/// The issue's shape: A (optional) above B, then C.
private struct Fields: View {
    let probe: Probe
    @State var showFirst: Bool
    @State var showB = true
    @State var a = "aa"
    @State var b = "bee"
    @State var c = "sea"
    var body: some View {
        let _ = { probe.showFirst = $showFirst; probe.showB = $showB }()
        VStack {
            if showFirst { TextField("A", text: $a) }
            if showB { TextField("B", text: $b) }
            TextField("C", text: $c)
        }
    }
}

/// A field (optional) above a TextEditor.
private struct FieldAboveEditor: View {
    let probe: Probe
    @State var showFirst = false
    @State var field = "aa"
    @State var notes = "one\ntwo\nthree"
    var body: some View {
        let _ = { probe.showFirst = $showFirst }()
        VStack {
            if showFirst { TextField("A", text: $field) }
            TextEditor(text: $notes)
        }
    }
}

private struct Reordered: View {
    let probe: Probe
    @State var order = [1, 2, 3]
    var body: some View {
        let _ = { probe.order = $order }()
        VStack {
            ForEach(order, id: \.self) { id in
                TextField("f", text: .constant("f\(id)"))
            }
        }
    }
}

/// A field in a stateful child, below inputs the parent inserts.
private struct ChildField: View {
    @State var text = "child"
    var body: some View { TextField("child", text: $text) }
}

private struct ParentOfChild: View {
    let probe: Probe
    @State var tick = 0
    @State var other = "other"
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            ForEach(0..<tick, id: \.self) { _ in TextField("o", text: $other) }
            ChildField()
        }
    }
}

/// Buttons with one label: only their identity tells them apart.
private struct SameLabelButtons: View {
    let probe: Probe
    @State var order = [1, 2, 3]
    var body: some View {
        let _ = { probe.order = $order }()
        VStack {
            ForEach(order, id: \.self) { id in
                Button("Go") { probe.clicked.append(id) }
            }
        }
    }
}

/// ForEach rows whose text changes, with the same ids.
private struct TickingRows: View {
    let probe: Probe
    @State var tick = 0
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            ForEach([1, 2, 3], id: \.self) { id in Text("row \(id) tick \(tick)") }
        }
    }
}

private struct Sliders: View {
    let probe: Probe
    @State var showFirst = true
    var body: some View {
        let _ = { probe.showFirst = $showFirst }()
        VStack {
            if showFirst { Slider(value: .constant(0.1), in: 0...1) }
            Slider(value: .constant(0.2), in: 0...1)
            Slider(value: .constant(0.3), in: 0...1)
        }
    }
}

private struct Steppers: View {
    let probe: Probe
    @State var showFirst = true
    var body: some View {
        let _ = { probe.showFirst = $showFirst }()
        VStack {
            if showFirst { Stepper("s1", value: .constant(1), in: 0...5) }
            Stepper("s2", value: .constant(2), in: 0...5)
            Stepper("s3", value: .constant(3), in: 0...5)
        }
    }
}

private struct Toggles: View {
    let probe: Probe
    @State var showFirst = true
    var body: some View {
        let _ = { probe.showFirst = $showFirst }()
        VStack {
            if showFirst { Toggle("t1", isOn: .constant(true)) }
            Toggle("t2", isOn: .constant(true))
            Toggle("t3", isOn: .constant(true))
        }
    }
}

final class GTK4FocusByIdentityTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    // MARK: Text inputs

    /// The issue's repro: removing the input above keeps the focus, and the
    /// selection, on B.
    func testRemovingAnInputAboveKeepsFocus() throws {
        let probe = Probe()
        try withWindow(Fields(probe: probe, showFirst: true)) { root in
            try focus("bee", in: root, select: (1, 2))
            set(probe.showFirst, false)
            XCTAssertEqual(entries(in: root).count, 2, "the rebuild didn't run")
            XCTAssertEqual(focusedText(in: root), "bee")
            XCTAssertEqual(selection(of: try field("bee", in: root)), [1, 2])
        }
    }

    func testInsertingAnInputAboveKeepsFocus() throws {
        let probe = Probe()
        try withWindow(Fields(probe: probe, showFirst: false)) { root in
            try focus("bee", in: root, select: (0, 3))
            set(probe.showFirst, true)
            XCTAssertEqual(entries(in: root).count, 3)
            XCTAssertEqual(focusedText(in: root), "bee")
            XCTAssertEqual(selection(of: try field("bee", in: root)), [0, 3])
        }
    }

    /// Focus follows the element when a ForEach of fields is reordered.
    func testReorderKeepsFocusOnTheElement() throws {
        let probe = Probe()
        try withWindow(Reordered(probe: probe)) { root in
            try focus("f2", in: root, select: (1, 1))
            set(probe.order, [3, 1, 2])
            XCTAssertEqual(entries(in: root).map(text), ["f3", "f1", "f2"])
            XCTAssertEqual(focusedText(in: root), "f2")
        }
    }

    /// The focused input removed: no input gets the focus (the index match
    /// gave it to C).
    func testRemovingTheFocusedInputFocusesNoInput() throws {
        let probe = Probe()
        try withWindow(Fields(probe: probe, showFirst: true)) { root in
            try focus("bee", in: root, select: (0, 0))
            set(probe.showB, false)
            XCTAssertEqual(entries(in: root).count, 2)
            XCTAssertNil(focusedText(in: root))
        }
    }

    /// An unfocused field's selection goes back to that field, after an
    /// input is inserted above it.
    func testSelectionStaysWithItsField() throws {
        let probe = Probe()
        try withWindow(Fields(probe: probe, showFirst: false)) { root in
            gtk_editable_select_region(OpaquePointer(try field("sea", in: root)), 1, 2)
            try focus("bee", in: root, select: (0, 0))
            XCTAssertEqual(selection(of: try field("sea", in: root)), [1, 2])
            set(probe.showFirst, true)
            XCTAssertEqual(entries(in: root).count, 3)
            XCTAssertEqual(selection(of: try field("sea", in: root)), [1, 2])
            XCTAssertEqual(selection(of: try field("bee", in: root)), [0, 0])
            XCTAssertEqual(focusedText(in: root), "bee")
        }
    }

    /// #351: the rebuild doesn't release PRIMARY while the focused field owns
    /// it. On X11 a release and the restored field's claim in the same server
    /// millisecond collapse the restored selection to its start ([0, 0]).
    func testRebuildKeepsTheFocusedFieldsPrimarySelection() throws {
        let probe = Probe()
        try withWindow(Fields(probe: probe, showFirst: false)) { root in
            let primary = try ownPrimary("bee", in: root, select: (0, 3))
            let watch = PrimaryWatch(primary)
            set(probe.showFirst, true)
            XCTAssertEqual(entries(in: root).count, 3)
            XCTAssertEqual(focusedText(in: root), "bee")
            XCTAssertEqual(selection(of: try field("bee", in: root)), [0, 3])
            XCTAssertFalse(watch.released, "the rebuild released PRIMARY")
            XCTAssertEqual(primaryText(primary), "bee")
        }
    }

    /// The focused field gone: PRIMARY is released, as removing it would.
    func testRemovingTheFocusedFieldReleasesPrimary() throws {
        let probe = Probe()
        try withWindow(Fields(probe: probe, showFirst: true)) { root in
            let primary = try ownPrimary("bee", in: root, select: (1, 3))
            set(probe.showB, false)
            XCTAssertEqual(entries(in: root).count, 2)
            XCTAssertNil(focusedText(in: root))
            XCTAssertNil(gdk_clipboard_get_content(primary))
        }
    }

    /// #351 for a TextEditor: its GtkTextBuffer owns PRIMARY and releases it
    /// the same way when the text view goes. The rebuild keeps the focus,
    /// the selection and PRIMARY.
    func testRebuildKeepsTheFocusedEditorsPrimarySelection() throws {
        let probe = Probe()
        try withWindow(FieldAboveEditor(probe: probe)) { root in
            let primary = try ownPrimaryInEditor(in: root, select: (4, 7))
            let watch = PrimaryWatch(primary)
            set(probe.showFirst, true)
            XCTAssertEqual(entries(in: root).count, 1, "the rebuild didn't run")
            let editor = try XCTUnwrap(textView(in: root))
            XCTAssertEqual(focus(of: root), editor)
            XCTAssertEqual(editorSelection(of: editor), [4, 7])
            XCTAssertFalse(watch.released, "the rebuild released PRIMARY")
            XCTAssertEqual(primaryText(primary), "two")
        }
    }

    /// A field in a stateful child keeps the focus when the parent inserts
    /// an input above it.
    func testFieldInStatefulChildKeepsFocus() throws {
        let probe = Probe()
        try withWindow(ParentOfChild(probe: probe)) { root in
            try focus("child", in: root, select: (2, 4))
            set(probe.tick, 1)
            XCTAssertEqual(entries(in: root).count, 2)
            XCTAssertEqual(focusedText(in: root), "child")
            XCTAssertEqual(selection(of: try field("child", in: root)), [2, 4])
        }
    }

    /// A field rendered outside any pass has no key (it falls back to the
    /// index); one rendered in a pass has one.
    func testOnlyFieldsRenderedInAPassAreKeyed() throws {
        let loose = widgetFromOpaque(gtkRenderView(TextField("x", text: .constant("loose"))))
        g_object_ref_sink(gpointer(loose))
        defer { g_object_unref(gpointer(loose)) }
        XCTAssertNil(gtkInputKey(of: loose))
        try withWindow(Fields(probe: Probe(), showFirst: false)) { root in
            XCTAssertNotNil(gtkInputKey(of: try field("bee", in: root)))
        }
    }

    // MARK: Other controls

    /// Same-label buttons, the one above the focused one removed: the focus
    /// stays on the button's view (the label match gave it to the button
    /// now at its old position).
    func testRemovingASameLabelButtonAboveKeepsFocus() throws {
        let probe = Probe()
        try withWindow(SameLabelButtons(probe: probe)) { root in
            let before = buttons("Go", in: root)
            XCTAssertEqual(before.count, 3)
            gtk_widget_grab_focus(before[1])
            spin()
            set(probe.order, [2, 3])
            XCTAssertEqual(buttons("Go", in: root).count, 2)
            let focused = try XCTUnwrap(focusedButton(in: root))
            click(focused)
            XCTAssertEqual(probe.clicked, [2], "the focus moved to another button")
        }
    }

    /// #330: same-label buttons reordered. The narrow path doesn't keep the
    /// widgets in their slots (each with the other's action); the reorder
    /// rebuilds, and the focus follows the button's element.
    func testReorderedSameLabelButtonsKeepFocus() throws {
        let probe = Probe()
        try withWindow(SameLabelButtons(probe: probe)) { root in
            let before = buttons("Go", in: root)
            XCTAssertEqual(before.count, 3)
            before.forEach(mark)
            gtk_widget_grab_focus(before[1])
            spin()
            set(probe.order, [3, 1, 2])
            let after = buttons("Go", in: root)
            XCTAssertEqual(after.count, 3)
            XCTAssertFalse(after.contains(where: isMarked), "the narrow path kept the widgets in their slots")
            after.forEach(click)
            XCTAssertEqual(probe.clicked, [3, 1, 2], "the buttons' actions don't follow their elements")
            probe.clicked = []
            let focused = try XCTUnwrap(focusedButton(in: root))
            click(focused)
            XCTAssertEqual(probe.clicked, [2], "the focus stayed with the slot")
        }
    }

    /// #330: the same rows with new text still update in place.
    func testUnchangedRowsStillUpdateInPlace() throws {
        let probe = Probe()
        try withWindow(TickingRows(probe: probe)) { root in
            let rows = labels(in: root).filter { labelText($0).hasPrefix("row ") }
            XCTAssertEqual(rows.count, 3)
            rows.forEach(mark)
            set(probe.tick, 1)
            let after = labels(in: root).filter { labelText($0).hasPrefix("row ") }
            XCTAssertTrue(after.allSatisfy(isMarked), "the rows were rebuilt")
            XCTAssertEqual(after.map(labelText), ["row 1 tick 1", "row 2 tick 1", "row 3 tick 1"])
        }
    }

    /// The focused button removed: no button gets the focus.
    func testRemovingTheFocusedButtonFocusesNoButton() throws {
        let probe = Probe()
        try withWindow(SameLabelButtons(probe: probe)) { root in
            gtk_widget_grab_focus(buttons("Go", in: root)[1])
            spin()
            set(probe.order, [1, 3])
            XCTAssertEqual(buttons("Go", in: root).count, 2)
            XCTAssertNil(focusedButton(in: root), "a button took the focus")
        }
    }

    /// A slider above removed: the focus stays on the same slider.
    func testRemovingASliderAboveKeepsFocus() throws {
        let probe = Probe()
        try withWindow(Sliders(probe: probe)) { root in
            let before = scales(in: root)
            XCTAssertEqual(before.count, 3)
            gtk_widget_grab_focus(before[1])
            spin()
            set(probe.showFirst, false)
            XCTAssertEqual(scales(in: root).count, 2)
            let focused = try XCTUnwrap(focus(of: root))
            XCTAssertEqual(typeName(focused), "GtkScale")
            XCTAssertEqual(gtk_range_get_value(UnsafeMutableRawPointer(focused).assumingMemoryBound(to: GtkRange.self)), 0.2, accuracy: 0.001)
        }
    }

    /// A stepper's + button keeps the focus when a stepper above goes.
    func testRemovingAStepperAboveKeepsFocusInTheStepper() throws {
        let probe = Probe()
        try withWindow(Steppers(probe: probe)) { root in
            let plus = try XCTUnwrap(stepperButtons("s2", in: root).last)
            gtk_widget_grab_focus(plus)
            spin()
            set(probe.showFirst, false)
            XCTAssertTrue(stepperButtons("s1", in: root).isEmpty, "the rebuild didn't run")
            let focused = try XCTUnwrap(focus(of: root))
            XCTAssertEqual(focused, stepperButtons("s2", in: root).last, "focus isn't on s2's + button")
        }
    }

    /// A toggle above removed: the focus stays on the same toggle (before,
    /// a focused toggle lost the focus on every rebuild).
    func testRemovingAToggleAboveKeepsFocus() throws {
        let probe = Probe()
        try withWindow(Toggles(probe: probe)) { root in
            let t2 = try XCTUnwrap(toggle("t2", in: root))
            gtk_widget_grab_focus(t2)
            XCTAssertEqual(focus(of: root), t2)
            spin()
            set(probe.showFirst, false)
            XCTAssertNil(toggle("t1", in: root), "the rebuild didn't run")
            XCTAssertEqual(focus(of: root), toggle("t2", in: root))
        }
    }
}

// MARK: - Helpers

private func set<T>(_ binding: Binding<T>?, _ value: T) {
    binding?.wrappedValue = value
    spin()
    // Under load the rebuild (an idle source) can still be waiting after
    // the spin: run what's pending, within a bound.
    let end = Date().addingTimeInterval(5)
    while g_main_context_pending(nil) != 0, Date() < end {
        _ = g_main_context_iteration(nil, 0)
    }
}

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

private func all(_ type: String, in root: Widget) -> [Widget] {
    var found: [Widget] = []
    walk(root) { if typeName($0) == type { found.append($0) } }
    return found
}

private func entries(in root: Widget) -> [Widget] { all("GtkEntry", in: root) }
private func scales(in root: Widget) -> [Widget] { all("GtkScale", in: root) }
private func labels(in root: Widget) -> [Widget] { all("GtkLabel", in: root) }

private func text(_ entry: Widget) -> String {
    String(cString: gtk_editable_get_text(OpaquePointer(entry)))
}

private func labelText(_ label: Widget) -> String {
    gtk_label_get_text(OpaquePointer(label)).map { String(cString: $0) } ?? ""
}

private func field(_ value: String, in root: Widget) throws -> Widget {
    try XCTUnwrap(entries(in: root).first { text($0) == value }, "no field \"\(value)\"")
}

private func selection(of entry: Widget) -> [Int] {
    var start: gint = 0, end: gint = 0
    if gtk_editable_get_selection_bounds(OpaquePointer(entry), &start, &end) == 0 {
        let position = Int(gtk_editable_get_position(OpaquePointer(entry)))
        return [position, position]
    }
    return [Int(start), Int(end)]
}

/// The window's focus widget.
private func focus(of root: Widget) -> Widget? {
    guard let window = gtk_widget_get_root(root) else { return nil }
    return gtk_root_get_focus(window)
}

/// The nearest ancestor of the focus widget (or itself) of `type`.
private func focused(_ type: String, in root: Widget) -> Widget? {
    var current = focus(of: root)
    while let c = current {
        if typeName(c) == type { return c }
        current = gtk_widget_get_parent(c)
    }
    return nil
}

/// The text of the focused field, or nil when no field has the focus.
private func focusedText(in root: Widget) -> String? {
    focused("GtkEntry", in: root).map(text)
}

private func focusedButton(in root: Widget) -> Widget? {
    focused("GtkButton", in: root)
}

private func focus(_ value: String, in root: Widget, select range: (gint, gint)) throws {
    let entry = try field(value, in: root)
    gtk_widget_grab_focus(entry)
    gtk_editable_select_region(OpaquePointer(entry), range.0, range.1)
    spin()
    XCTAssertEqual(focusedText(in: root), value)
    XCTAssertEqual(selection(of: entry), [Int(range.0), Int(range.1)])
}

/// Focus the field and select `range` so that it owns PRIMARY, as a mouse
/// or Shift+arrow selection does: GtkText claims it on a selection change
/// while it has the focus, which needs its window active.
private func ownPrimary(_ value: String, in root: Widget, select range: (gint, gint)) throws -> OpaquePointer {
    let window = UnsafeMutableRawPointer(try XCTUnwrap(gtk_widget_get_root(root)))
        .assumingMemoryBound(to: GtkWindow.self)
    let end = Date().addingTimeInterval(3)
    while gtk_window_is_active(window) == 0, Date() < end { spin(0.02) }
    guard gtk_window_is_active(window) != 0 else {
        throw XCTSkip("the window never became active")
    }
    try focus(value, in: root, select: range)
    let text = try XCTUnwrap(focus(of: root))
    // Another non-empty selection first: an empty one would release PRIMARY,
    // and a claim right after a release is what #351 is about.
    let whole = (gint(0), gint(value.count))
    let other = range == whole ? (gint(0), gint(1)) : whole
    gtk_editable_select_region(OpaquePointer(text), other.0, other.1)
    gtk_editable_select_region(OpaquePointer(text), range.0, range.1)
    spin()
    let primary = try XCTUnwrap(gtk_widget_get_primary_clipboard(text))
    guard gdk_clipboard_is_local(primary) != 0 else {
        throw XCTSkip("the field didn't claim PRIMARY")
    }
    let selected = String(value.dropFirst(Int(range.0)).prefix(Int(range.1 - range.0)))
    XCTAssertEqual(primaryText(primary), selected)
    return primary
}

/// Focus the editor and select `range` (character offsets) so that its
/// buffer owns PRIMARY, as a mouse or Shift+arrow selection does.
private func ownPrimaryInEditor(in root: Widget, select range: (gint, gint)) throws -> OpaquePointer {
    let window = UnsafeMutableRawPointer(try XCTUnwrap(gtk_widget_get_root(root)))
        .assumingMemoryBound(to: GtkWindow.self)
    let end = Date().addingTimeInterval(3)
    while gtk_window_is_active(window) == 0, Date() < end { spin(0.02) }
    guard gtk_window_is_active(window) != 0 else {
        throw XCTSkip("the window never became active")
    }
    let editor = try XCTUnwrap(textView(in: root))
    gtk_widget_grab_focus(editor)
    // Another non-empty selection first: an empty one would release PRIMARY.
    selectInEditor(editor, (0, 1))
    selectInEditor(editor, range)
    spin()
    XCTAssertEqual(focus(of: root), editor)
    XCTAssertEqual(editorSelection(of: editor), [Int(range.0), Int(range.1)])
    let primary = try XCTUnwrap(gtk_widget_get_primary_clipboard(editor))
    guard gdk_clipboard_is_local(primary) != 0 else {
        throw XCTSkip("the editor didn't claim PRIMARY")
    }
    return primary
}

private func textView(in root: Widget) -> Widget? { all("GtkTextView", in: root).first }

private func editorBuffer(_ editor: Widget) -> UnsafeMutablePointer<GtkTextBuffer> {
    gtk_text_view_get_buffer(UnsafeMutableRawPointer(editor).assumingMemoryBound(to: GtkTextView.self))!
}

private func selectInEditor(_ editor: Widget, _ range: (gint, gint)) {
    let buffer = editorBuffer(editor)
    var start = GtkTextIter(), end = GtkTextIter()
    gtk_text_buffer_get_iter_at_offset(buffer, &start, range.0)
    gtk_text_buffer_get_iter_at_offset(buffer, &end, range.1)
    gtk_text_buffer_select_range(buffer, &start, &end)
}

/// The editor's selection as character offsets, or its caret twice.
private func editorSelection(of editor: Widget) -> [Int] {
    let buffer = editorBuffer(editor)
    var start = GtkTextIter(), end = GtkTextIter()
    if gtk_text_buffer_get_selection_bounds(buffer, &start, &end) == 0 {
        gtk_text_buffer_get_iter_at_mark(buffer, &start, gtk_text_buffer_get_insert(buffer))
        let caret = Int(gtk_text_iter_get_offset(&start))
        return [caret, caret]
    }
    return [Int(gtk_text_iter_get_offset(&start)), Int(gtk_text_iter_get_offset(&end))]
}

/// The text PRIMARY offers, when this app owns it. A text buffer's content
/// offers the buffer itself: then its selected text.
private func primaryText(_ primary: OpaquePointer) -> String? {
    guard let content = gdk_clipboard_get_content(primary) else { return nil }
    var bufferValue = GValue()
    g_value_init(&bufferValue, gtk_text_buffer_get_type())
    defer { g_value_unset(&bufferValue) }
    if gdk_content_provider_get_value(content, &bufferValue, nil) != 0,
       let object = g_value_get_object(&bufferValue) {
        let buffer = UnsafeMutableRawPointer(object).assumingMemoryBound(to: GtkTextBuffer.self)
        var start = GtkTextIter(), end = GtkTextIter()
        guard gtk_text_buffer_get_selection_bounds(buffer, &start, &end) != 0,
              let chars = gtk_text_buffer_get_text(buffer, &start, &end, 0) else { return nil }
        defer { g_free(chars) }
        return String(cString: chars)
    }
    var value = GValue()
    g_value_init(&value, g_type_from_name("gchararray"))
    defer { g_value_unset(&value) }
    guard gdk_content_provider_get_value(content, &value, nil) != 0,
          let chars = g_value_get_string(&value) else { return nil }
    return String(cString: chars)
}

/// Records whether PRIMARY's content is ever released (set to none).
private final class PrimaryWatch {
    private let primary: OpaquePointer
    private var handler: gulong = 0
    var released = false

    init(_ primary: OpaquePointer) {
        self.primary = primary
        handler = g_signal_connect_data(
            gpointer(primary), "changed",
            unsafeBitCast({ (clipboard: gpointer?, userData: gpointer?) in
                let watch = Unmanaged<PrimaryWatch>.fromOpaque(userData!).takeUnretainedValue()
                if gdk_clipboard_get_content(OpaquePointer(clipboard)) == nil { watch.released = true }
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
    }

    deinit { g_signal_handler_disconnect(gpointer(primary), handler) }
}

/// The buttons labelled `title`, in tree order.
private func buttons(_ title: String, in root: Widget) -> [Widget] {
    all("GtkButton", in: root).filter { button in
        labels(in: button).map(labelText).joined(separator: " ") == title
    }
}

/// The buttons of the stepper labelled `title` (− then +).
private func stepperButtons(_ title: String, in root: Widget) -> [Widget] {
    guard let label = labels(in: root).first(where: { labelText($0) == title }),
          let row = gtk_widget_get_parent(label) else { return [] }
    return all("GtkButton", in: row)
}

/// The check button labelled `title`.
private func toggle(_ title: String, in root: Widget) -> Widget? {
    all("GtkCheckButton", in: root).first { button in
        labels(in: button).map(labelText).contains(title)
    }
}

private let markKey = "gtk4-focus-by-identity-test-mark"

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

/// Emit the button's "clicked" signal now (activate waits for a timeout).
private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}
