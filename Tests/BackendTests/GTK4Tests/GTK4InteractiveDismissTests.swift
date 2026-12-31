import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.interactiveDismissDisabled()`, as measured in SwiftUI on macOS 27.3.1.
/// Real mapped windows; keys are given to their key controllers.
final class GTK4InteractiveDismissTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    // MARK: - Sheets

    /// Anywhere in the content; the first one decides, also a `false`.
    func testWhichOneDecides() {
        sheet("none", closes: true) { Text("a") }
        sheet("on the content", closes: false) { Text("a").interactiveDismissDisabled() }
        sheet("deep inside", closes: false) { VStack { Text("a"); HStack { Inside() } } }
        sheet("under modifiers", closes: false) { Text("a").interactiveDismissDisabled().padding(4).frame(width: 90) }
        sheet("false", closes: true) { Text("a").interactiveDismissDisabled(false) }
        sheet("outer false", closes: true) { Text("a").interactiveDismissDisabled().interactiveDismissDisabled(false) }
        sheet("outer true", closes: false) { Text("a").interactiveDismissDisabled(false).interactiveDismissDisabled() }
        sheet("outer false, container", closes: true) { VStack { Inside() }.interactiveDismissDisabled(false) }
        sheet("outer true, container", closes: false) {
            VStack { Text("a").interactiveDismissDisabled(false) }.interactiveDismissDisabled()
        }
        sheet("first false", closes: true) { VStack { Text("a").interactiveDismissDisabled(false); Inside() } }
        sheet("first true", closes: false) { VStack { Inside(); Text("a").interactiveDismissDisabled(false) } }
        sheet("on a list", closes: false) { VStack { Group { Text("a"); Text("b") }.interactiveDismissDisabled() } }
        sheet("in a List", closes: false) { List { Text("a"); Inside() } }
    }

    /// The window's close button, which macOS sheets don't have.
    func testCloseButton() {
        sheet("off", closes: true, by: closeButton) { Text("a") }
        sheet("on", closes: false, by: closeButton) { Text("a").interactiveDismissDisabled() }
        check("cover, off", closes: true, by: closeButton) { Presenter(.cover) { Text("a") } }
        check("cover, on", closes: false, by: closeButton) { Presenter(.cover) { Text("a").interactiveDismissDisabled() } }
    }

    /// What the app does still closes it.
    func testTheAppCloses() {
        for kind in [Kind.sheet, .cover] {
            with(Presenter(kind) { Text("a").interactiveDismissDisabled() }) {
                open?.wrappedValue = false
                settle()
                XCTAssertEqual(windows(), [], "\(kind)")
                XCTAssertEqual(log, ["dismissed"], "\(kind)")
            }
            with(Presenter(kind) { Dismissing().interactiveDismissDisabled() }) {
                dismiss?()
                settle()
                XCTAssertEqual(windows(), [], "\(kind)")
                XCTAssertEqual(open?.wrappedValue, false, "\(kind)")
                XCTAssertEqual(log, ["dismissed"], "\(kind)")
            }
        }
        sheet("cancel button", closes: true) {
            Button("Cancel") { open?.wrappedValue = false }.keyboardShortcut(.cancelAction).interactiveDismissDisabled()
        }
    }

    /// While the sheet is open, from the presenting view, the content's own
    /// state, and that of a view inside it.
    func testItChanges() {
        func check<V: View>(_ name: String, _ view: V) {
            with(view) {
                let sheet = windows()
                escape(sheet[0])
                guard windows() == sheet else { return XCTFail("\(name): it closed") }
                for value in [false, true] {
                    flag?.wrappedValue = value
                    settle()
                }
                escape(sheet[0])
                guard windows() == sheet else { return XCTFail("\(name): it closed, on again") }
                flag?.wrappedValue = false
                settle()
                escape(sheet[0])
                XCTAssertEqual(windows(), [], "\(name): off")
            }
        }
        check("content", Presenter(.sheet) { Changing() })
        check("a view inside", Presenter(.sheet) { VStack { Text("a"); Changing() } })
        check("the presenter", ChangingPresenter())
        check("comes and goes", Presenter(.sheet) { VStack { Text("a"); ComingAndGoing() } })
    }

    /// In an inner sheet it's about that one; on the presenting view, nothing.
    func testOtherPresentations() {
        check("on the presenter", closes: true) { Presenter(.sheet) { Text("a") }.interactiveDismissDisabled() }
        with(Presenter(.sheet) { Outer() }) {
            let outer = windows()
            innerOpen?.wrappedValue = true
            settle()
            let inner = windows().filter { !outer.contains($0) }
            XCTAssertEqual(inner.count, 1)
            guard let inner = inner.first else { return }
            escape(inner)
            XCTAssertEqual(windows().count, 2, "the inner sheet closed")
            innerOpen?.wrappedValue = false
            settle()
            XCTAssertEqual(windows(), outer)
            escape(outer[0])
            XCTAssertEqual(windows(), [], "the outer sheet didn't close")
        }
        // A popover in the sheet, open: not about the sheet.
        with(Presenter(.sheet) { InnerPopover() }) {
            innerOpen?.wrappedValue = true
            settle()
            let sheet = windows()
            closeButton(sheet[0])
            XCTAssertEqual(windows(), [])
        }
    }

    /// No close and no question; without the modifier, the question.
    func testWithADismissalQuestion() {
        for button in [false, true] {
            with(Presenter(.sheet) { Asking().interactiveDismissDisabled() }) {
                let sheet = windows()
                if button { closeButton(sheet[0]) } else { escape(sheet[0]) }
                XCTAssertEqual(windows(), sheet)
                XCTAssertEqual(asking?.wrappedValue, false)
                XCTAssertEqual(open?.wrappedValue, true)
            }
            with(Presenter(.sheet) { Asking() }) {
                if button { closeButton(windows()[0]) } else { escape(windows()[0]) }
                XCTAssertEqual(windows().count, 2, "didn't ask")
                asking?.wrappedValue = false
                settle()
            }
        }
    }

    // MARK: - Popovers

    /// GTK closes one on a click outside if its `autohide` is on.
    func testPopover() throws {
        func check<V: View>(_ name: String, closes: Bool, @ViewBuilder _ content: @escaping () -> V) throws {
            try withPopover(Presenter(.popover, content: content)) { popover in
                XCTAssertEqual(autohides(popover), closes, name)
                escape(popover)
                XCTAssertEqual(gtk_widget_get_mapped(popover) != 0, !closes, name)
                XCTAssertEqual(open?.wrappedValue, !closes, name)
                guard !closes else { return }
                open?.wrappedValue = false
                settle()
                XCTAssertEqual(gtk_widget_get_mapped(popover), 0, "\(name): the app didn't close it")
            }
        }
        try check("none", closes: true) { Text("a") }
        try check("on", closes: false) { Text("a").interactiveDismissDisabled() }
        try check("inside", closes: false) { VStack { TextField("b", text: .constant("")); Inside() } }
        try check("first false", closes: true) { VStack { Text("a").interactiveDismissDisabled(false); Inside() } }
    }

    /// It stays open, with its focus and state, as it changes.
    func testPopoverChanges() throws {
        try withPopover(Presenter(.popover) { VStack { TextField("name", text: .constant("x")); Changing() } }) { popover in
            XCTAssertFalse(autohides(popover))
            let entry = try XCTUnwrap(find("GtkText", in: popover))
            gtk_widget_grab_focus(entry)
            for value in [false, true, false] {
                flag?.wrappedValue = value
                settle()
                XCTAssertEqual(autohides(popover), !value)
                XCTAssertNotEqual(gtk_widget_get_mapped(popover), 0, "it closed")
                XCTAssertEqual(open?.wrappedValue, true)
                XCTAssertNotEqual(gtk_widget_has_focus(entry), 0, "lost the focus, \(value)")
            }
            escape(popover)
            XCTAssertEqual(open?.wrappedValue, false)
            XCTAssertEqual(gtk_widget_get_mapped(popover), 0)
        }
    }

    /// Escape in it doesn't reach the sheet it is in, and runs its own
    /// `.cancelAction` button. With nothing to focus in it, too.
    func testPopoverInASheet() throws {
        for hasButton in [false, true] {
            with(Presenter(.sheet) { PopoverInSheet(hasButton: hasButton) }) {
                let sheet = windows()
                innerOpen?.wrappedValue = true
                settle()
                guard let popover = find("GtkPopover", in: sheet[0]) else { return XCTFail("no popover") }
                let focus = gtk_root_get_focus(gtk_widget_get_root(popover))
                XCTAssertTrue(focus.map { $0 == popover || gtk_widget_is_ancestor($0, popover) != 0 } ?? false,
                              "keys don't go to the popover")
                escape(popover)
                XCTAssertEqual(windows(), sheet)
                XCTAssertEqual(innerOpen?.wrappedValue, true)
                XCTAssertEqual(log, hasButton ? ["cancel"] : [])
                // Before the windows go: destroying the presenter's while a
                // popover in its sheet is open, any popover, ends a Wayland app.
                innerOpen?.wrappedValue = false
                settle()
            }
        }
    }

    // MARK: - Layout

    /// A list under it still joins its container.
    func testLayout() {
        func places<V: View>(_ view: V) -> [String] {
            let window = gtk_window_new()!
            defer { gtk_window_destroy(windowPointer(window)) }
            gtk_window_set_default_size(windowPointer(window), 400, 300)
            gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
            gtk_window_present(windowPointer(window))
            settle()
            return labels(in: window).map { label in
                var bounds = graphene_rect_t()
                _ = gtk_widget_compute_bounds(label, window, &bounds)
                return "\(String(cString: gtk_label_get_text(OpaquePointer(label)))) \(bounds.origin.x),\(bounds.origin.y) \(bounds.size.width)"
            }
        }
        func same<A: View, B: View>(_ name: String, _ a: A, _ b: B, line: UInt = #line) {
            let expected = places(b)
            XCTAssertGreaterThan(expected.count, 1, name, line: line)
            XCTAssertEqual(places(a), expected, name, line: line)
        }
        same("HStack", HStack(spacing: 20) { Group { Text("a"); Text("b") }.interactiveDismissDisabled(); Text("c") },
             HStack(spacing: 20) { Text("a"); Text("b"); Text("c") })
        same("custom view", HStack(spacing: 20) { Two().interactiveDismissDisabled(); Text("c") },
             HStack(spacing: 20) { Text("a"); Text("b"); Text("c") })
        same("List", List { Group { Text("a"); Text("b") }.interactiveDismissDisabled(); Text("c") },
             List { Text("a"); Text("b"); Text("c") })
        same("List, custom view", List { Two().interactiveDismissDisabled(); Text("c") },
             List { Text("a"); Text("b"); Text("c") })
        same("filling", HStack { Text("a").frame(maxWidth: .infinity).interactiveDismissDisabled(); Text("c") },
             HStack { Text("a").frame(maxWidth: .infinity); Text("c") })
        same("Spacer", HStack { Text("a"); Spacer().interactiveDismissDisabled(); Text("c") },
             HStack { Text("a"); Spacer(); Text("c") })
    }

    // MARK: - Helpers

    private func settle() { settleWindows(atLeast: 0.1) }

    private func sheet<V: View>(_ name: String, closes: Bool, by close: ((Widget) -> Void)? = nil, line: UInt = #line,
                                @ViewBuilder _ content: @escaping () -> V) {
        check(name, closes: closes, by: close, line: line) { Presenter(.sheet, content: content) }
    }

    private func check<V: View>(_ name: String, closes: Bool, by close: ((Widget) -> Void)? = nil, line: UInt = #line,
                                _ view: () -> V) {
        with(view(), line: line) {
            let before = windows()
            (close ?? escape)(before[0])
            XCTAssertEqual(windows(), closes ? [] : before, name, line: line)
            XCTAssertEqual(open?.wrappedValue, !closes, name, line: line)
            XCTAssertEqual(log, closes ? ["dismissed"] : [], name, line: line)
        }
    }

    private func with<V: View>(_ view: V, line: UInt = #line, _ body: () -> Void) {
        present(view) { _ in
            if windows().count == 1 { body() } else { XCTFail("nothing presented", line: line) }
        }
    }

    private func withPopover<V: View>(_ view: V, line: UInt = #line, _ body: (Widget) throws -> Void) throws {
        try present(view) { window in
            let popover = try XCTUnwrap(find("GtkPopover", in: window), line: line)
            XCTAssertNotEqual(gtk_widget_get_mapped(popover), 0, line: line)
            g_object_ref(gpointer(popover))
            defer { g_object_unref(gpointer(popover)) }
            try body(popover)
        }
    }

    private func present<V: View>(_ view: V, _ body: (Widget) throws -> Void) rethrows {
        (open, innerOpen, flag, asking, dismiss, log) = (nil, nil, nil, nil, nil, [])
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        settle()
        open?.wrappedValue = true
        settle()
        defer {
            gtk_window_destroy(windowPointer(window))
            settle()
            windows().forEach { gtk_window_destroy(windowPointer($0)) }
        }
        try body(window)
    }

    private func closeButton(_ window: Widget) {
        gtk_window_close(windowPointer(window))
        settle()
    }

    private func autohides(_ popover: Widget) -> Bool {
        gtk_popover_get_autohide(UnsafeMutableRawPointer(popover).assumingMemoryBound(to: GtkPopover.self)) != 0
    }

    private func find(_ type: String, in root: Widget) -> Widget? { all(type, in: root).first }
    private func labels(in window: Widget) -> [Widget] {
        gtk_window_get_child(windowPointer(window)).map { all("GtkLabel", in: $0) } ?? []
    }
    private func all(_ type: String, in root: Widget) -> [Widget] {
        var found = gtkTestWidgetTypeName(root) == type ? [root] : []
        var child = gtk_widget_get_first_child(root)
        while let c = child { found += all(type, in: c); child = gtk_widget_get_next_sibling(c) }
        return found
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
nonisolated(unsafe) private var innerOpen: Binding<Bool>?
nonisolated(unsafe) private var flag: Binding<Bool>?
nonisolated(unsafe) private var asking: Binding<Bool>?
nonisolated(unsafe) private var dismiss: DismissAction?
nonisolated(unsafe) private var log: [String] = []

private func inPass(_ body: () -> Void) {
    if gtkCurrentPassLifecycle()?.recorder.isInPass == true { body() }
}

private enum Kind { case sheet, cover, popover }

private struct Presenter<V: View>: View {
    let kind: Kind
    let content: () -> V
    @SwiftOpenUI.State private var isOpen = false
    init(_ kind: Kind, @ViewBuilder content: @escaping () -> V) { (self.kind, self.content) = (kind, content) }

    @SwiftOpenUI.ViewBuilder var body: some View {
        let _ = inPass { open = $isOpen }
        switch kind {
        case .sheet: Text("presenter").sheet(isPresented: $isOpen, onDismiss: { log.append("dismissed") }, content: content)
        case .cover: Text("presenter").fullScreenCover(isPresented: $isOpen, onDismiss: { log.append("dismissed") }, content: content)
        case .popover: Text("presenter").popover(isPresented: $isOpen, content: content)
        }
    }
}

/// Changes what its sheet's content is given.
private struct ChangingPresenter: View {
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var isDisabled = true
    var body: some View {
        inPass { open = $isOpen; flag = $isDisabled }
        return Text("presenter").sheet(isPresented: $isOpen) { Text("a").interactiveDismissDisabled(isDisabled) }
    }
}

private struct Inside: View { var body: some View { Text("inside").interactiveDismissDisabled() } }
private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }

private struct Changing: View {
    @SwiftOpenUI.State private var isDisabled = true
    var body: some View {
        inPass { flag = $isDisabled }
        return Text("changing").interactiveDismissDisabled(isDisabled)
    }
}

private struct ComingAndGoing: View {
    @SwiftOpenUI.State private var isDisabled = true
    @ViewBuilder var body: some View {
        let _ = inPass { flag = $isDisabled }
        if isDisabled { Inside() } else { Text("off") }
    }
}

private struct Dismissing: View {
    @Environment(\.dismiss) private var action
    var body: some View {
        inPass { dismiss = action }
        return Text("a")
    }
}

private struct Outer: View {
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        inPass { innerOpen = $isOpen }
        return Text("outer").sheet(isPresented: $isOpen) { Inside() }
    }
}

private struct InnerPopover: View {
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        inPass { innerOpen = $isOpen }
        return Text("outer").popover(isPresented: $isOpen) { Inside() }
    }
}

private struct PopoverInSheet: View {
    let hasButton: Bool
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        inPass { innerOpen = $isOpen }
        return Text("sheet").popover(isPresented: $isOpen) {
            VStack {
                Inside()
                if hasButton { Button("Cancel") { log.append("cancel") }.keyboardShortcut(.cancelAction) }
            }
        }
    }
}

private struct Asking: View {
    @SwiftOpenUI.State private var isAsking = false
    var body: some View {
        inPass { asking = $isAsking }
        return Text("editor").dismissalConfirmationDialog("Discard?", shouldPresent: $isAsking, actions: [
            AlertButton("Discard", role: .destructive) {}, AlertButton("Keep", role: .cancel) {},
        ])
    }
}
