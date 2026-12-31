import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

nonisolated(unsafe) private var focusChanges = 0

/// What a view's widget has beside its content goes with it, and without a
/// message from GTK. Real mapped windows.
final class GTK4TeardownMessageTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    /// The widget didn't let go of its menu: GTK warned "still has children
    /// left", and each rebuild left a menu behind.
    func testContextMenuGoesWithItsView() throws {
        for content in Content.allCases {
            for isOpen in [false, true] {
                let window = show(Menus(content: content))
                menusGone = 0
                for step in 1...3 {
                    let menu = try XCTUnwrap(all("GtkPopoverMenu", in: window).first, "\(content)")
                    if isOpen {
                        gtk_swift_popover_popup(menu)
                        spin()
                        XCTAssertNotEqual(gtk_widget_get_mapped(menu), 0, "\(content): not open")
                    }
                    g_object_weak_ref(object(menu), { _, _ in menusGone += 1 }, nil)
                    if step < 3 { number?.wrappedValue += 1 } else { gtk_window_destroy(windowPointer(window)) }
                    spin(0.3)
                    XCTAssertEqual(menusGone, step, "\(content), open: \(isOpen), \(step < 3 ? "rebuild" : "window")")
                    if step < 3 { XCTAssertEqual(all("GtkPopoverMenu", in: window).count, 1, "\(content)") }
                }
            }
        }
    }

    /// With nothing to focus in it or in its window, GTK printed
    /// "gtk_widget_is_ancestor: assertion failed" (#607).
    func testPopoverWithoutAControlOpens() throws {
        messages = []
        let handler = g_log_set_handler("Gtk", GLogLevelFlags(rawValue: 1 << 3), // critical
                                        { _, _, message, _ in
            messages.append(String(cString: message!))
        }, nil)
        defer { g_log_remove_handler("Gtk", handler) }
        for hasButton in [false, true] {
            let window = show(Text("under").popover(isPresented: Binding.constant(true)) {
                VStack { Text("shown"); if hasButton { Button("button") {} } }
            })
            spin(0.3)
            let popover = try XCTUnwrap(all("GtkPopover", in: window).first)
            XCTAssertNotEqual(gtk_widget_get_mapped(popover), 0, "not open")
            // The first control has the focus; without one, nothing has.
            let focus = gtk_root_get_focus(gtk_widget_get_root(popover)).map { gtkTestWidgetTypeName($0) }
            XCTAssertEqual(focus, hasButton ? "GtkButton" : nil)
            gtk_window_destroy(windowPointer(window))
            spin(0.1)
        }
        // GTK 4.14 has another message when the window closes.
        XCTAssertEqual(messages.filter { $0.contains("gtk_widget_is_ancestor") }, [])
    }

    /// The window's focus doesn't change, not even briefly: a screen reader is
    /// told, and on GTK 4.14 a scroll view shows a new focus.
    func testPopoverWithoutAControlLeavesTheFocusAlone() {
        let window = show(Text("under"))
        let anchor = gtk_window_get_child(windowPointer(window))!
        let popover = gtk_popover_new()!
        gtk_swift_popover_set_child(popover, gtk_label_new("shown"))
        gtk_widget_set_parent(popover, anchor)
        spin(0.2)
        XCTAssertNil(gtk_root_get_focus(gtk_widget_get_root(anchor)))
        focusChanges = 0
        let changed: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, _ in focusChanges += 1 }
        g_signal_connect_data(gpointer(window), "notify::focus-widget", unsafeBitCast(changed, to: GCallback.self),
                              nil, nil, GConnectFlags(rawValue: 0))
        gtkPopupPopover(popover)
        spin(0.3)
        XCTAssertNotEqual(gtk_widget_get_mapped(popover), 0, "not open")
        XCTAssertEqual(focusChanges, 0)
        gtk_widget_unparent(popover)
        gtk_window_destroy(windowPointer(window))
        spin(0.1)
    }

    /// Its first control has the focus also if a widget outside took it while
    /// the popover opened, as GTK does it.
    func testPopoverTakesTheFocusFromOutside() {
        let window = show(Text("under"))
        let anchor = gtk_window_get_child(windowPointer(window))!
        let outside = gtk_button_new()!, popover = gtk_popover_new()!, inside = gtk_button_new()!
        gtk_widget_set_parent(outside, anchor)
        gtk_swift_popover_set_child(popover, inside)
        gtk_widget_set_parent(popover, anchor)
        spin(0.2)
        gtk_root_set_focus(gtk_widget_get_root(anchor), nil)
        let mapped: @convention(c) (gpointer?, gpointer?) -> Void = { _, outside in
            gtk_widget_grab_focus(outside!.assumingMemoryBound(to: GtkWidget.self))
        }
        g_signal_connect_data(gpointer(popover), "map", unsafeBitCast(mapped, to: GCallback.self),
                              gpointer(outside), nil, GConnectFlags(rawValue: 0))
        gtkPopupPopover(popover)
        XCTAssertEqual(gtk_root_get_focus(gtk_widget_get_root(anchor)), inside)
        gtk_widget_unparent(popover)
        gtk_widget_unparent(outside)
        gtk_window_destroy(windowPointer(window))
        spin(0.1)
    }

    /// A row waits for the window's next frame to see whether it's still
    /// there. The window closes first: "no handler with id".
    func testWindowClosesBeforeItsNextFrame() throws {
        messages = []
        let handler = g_log_set_handler("GLib-GObject", GLogLevelFlags(rawValue: 1 << 3), // critical
                                        { _, _, message, _ in
            messages.append(String(cString: message!))
        }, nil)
        defer { g_log_remove_handler("GLib-GObject", handler) }
        (appeared, disappeared) = ([], [])
        let window = show(Rows())
        let shown = Date().addingTimeInterval(5)
        while appeared.count < 3, Date() < shown { g_main_context_iteration(nil, 0) }
        XCTAssertEqual(appeared.sorted(), [0, 1, 2])
        XCTAssertEqual(disappeared, [])
        number?.wrappedValue += 1
        let limit = Date().addingTimeInterval(5)
        while !labels(in: window).contains("extra"), Date() < limit { g_main_context_iteration(nil, 0) }
        XCTAssertTrue(labels(in: window).contains("extra"))
        gtk_window_destroy(windowPointer(window))
        spin(0.5)
        XCTAssertEqual(messages, [])
        XCTAssertEqual(disappeared.sorted(), [0, 1, 2])
    }

    /// A large jump waits for the next layout to recover the rows. Closing
    /// first removes the frame clock's handler before recovery can run.
    func testWindowClosesBeforeScrollRecoveryLayout() throws {
        let handler = g_log_set_handler("GLib-GObject", GLogLevelFlags(rawValue: 1 << 3),
                                        { _, _, message, _ in
            messages.append(String(cString: message!))
        }, nil)
        defer { g_log_remove_handler("GLib-GObject", handler) }
        let forms: [(String, AnyView)] = [
            ("list", AnyView(List { ForEach(0..<500) { Text("row \($0)") } })),
            ("lazy stack", AnyView(LazyVStack { ForEach(0..<500) { Text("row \($0)") } })),
            ("grid", AnyView(ScrollView {
                LazyVGrid(columns: 2, data: Array(0..<500)) { Text("row \($0)").frame(height: 30) }
            })),
            ("nested stack", AnyView(ScrollView {
                VStack { Text("header"); LazyVStack { ForEach(0..<500) { Text("row \($0)") } } }
            })),
        ]
        for (name, view) in forms {
            for keepAdjustment in [false, true] {
                messages = []
                let window = show(view)
                let scrolled = try XCTUnwrap(all("GtkScrolledWindow", in: window).first, name)
                let adjustment = try XCTUnwrap(gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled)), name)
                let page = gtk_adjustment_get_page_size(adjustment)
                let end = gtk_adjustment_get_upper(adjustment) - page
                XCTAssertGreaterThan(end, page, name)
                // An adjustment retained elsewhere makes recovery's cleanup
                // happen after the window's frame clock has been disposed.
                if keepAdjustment { g_object_ref(gpointer(adjustment)) }
                gtk_adjustment_set_value(adjustment, end)
                // No main-loop iteration between the jump and destruction.
                gtk_window_destroy(windowPointer(window))
                spin(0.1)
                if keepAdjustment { g_object_unref(gpointer(adjustment)); spin(0.1) }
                XCTAssertEqual(messages, [], "\(name), retained adjustment: \(keepAdjustment)")
            }
        }
    }

    // MARK: - Helpers

    private func show<V: View>(_ view: V) -> Widget {
        number = nil
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 300, 200)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        spin()
        return window
    }

    private func spin(_ seconds: Double = 0.08) { settleWindows(atLeast: seconds) }

    private func object(_ widget: Widget) -> UnsafeMutablePointer<GObject> {
        UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    }

    private func all(_ type: String, in root: Widget) -> [Widget] {
        var found = gtkTestWidgetTypeName(root) == type ? [root] : []
        var child = gtk_widget_get_first_child(root)
        while let c = child { found += all(type, in: c); child = gtk_widget_get_next_sibling(c) }
        return found
    }

    private func labels(in root: Widget) -> [String] {
        all("GtkLabel", in: root).map { String(cString: gtk_label_get_text(OpaquePointer($0))) }
    }
}

// MARK: - Fixtures

private typealias Widget = UnsafeMutablePointer<GtkWidget>

nonisolated(unsafe) private var number: Binding<Int>?
nonisolated(unsafe) private var messages: [String] = []
nonisolated(unsafe) private var appeared: [Int] = []
nonisolated(unsafe) private var disappeared: [Int] = []
nonisolated(unsafe) private var menusGone = 0

private func keep(_ binding: Binding<Int>) {
    if gtkCurrentPassLifecycle()?.recorder.isInPass == true { number = binding }
}

private enum Content: CaseIterable { case text, stack, list, button }

private struct Menus: View {
    let content: Content
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View {
        let _ = keep($n)
        switch content {
        case .text: Text("text \(n)").contextMenu { MenuItem("item \(n)") {} }
        case .stack: VStack { Text("text \(n)"); Text("more") }.contextMenu { MenuItem("item \(n)") {} }
        case .list: List { Text("row \(n)") }.contextMenu { MenuItem("item \(n)") {} }
        case .button: Button("button \(n)") {}.contextMenu { MenuItem("item \(n)") {} }
        }
    }
}

private struct Rows: View {
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        keep($n)
        return VStack {
            // One view more: not updated in place.
            if n > 0 { Text("extra") }
            // It scrolls by itself, and gets the rest of the window: room for
            // every row, whatever the font. In a ScrollView it is so low that
            // the last row may be out of view, and never appear.
            LazyVStack {
                ForEach(0..<3) { row in
                    Text("row \(row)")
                        .onAppear { appeared.append(row) }
                        .onDisappear { disappeared.append(row) }
                }
            }
        }
    }
}
