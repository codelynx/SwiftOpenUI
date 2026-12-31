import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A sheet asks its content's `dismissalConfirmationDialog` before it closes,
/// also one in the body of a custom view, with that view's own state. It
/// used to close without asking. Real mapped windows.
final class GTK4DismissalQuestionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
        (open, edits, asks, asking, log) = (nil, nil, nil, nil, [])
    }

    /// Discard closes the sheet; the question is asked with what the
    /// content shows now.
    func testDiscard() throws {
        for nested in [false, true] {
            try withSheet(nested: nested) { sheet in
                edits?.wrappedValue = 3
                settleWindows(atLeast: 0.1)
                gtk_window_close(windowPointer(sheet))
                settleWindows(atLeast: 0.1)
                let question = try XCTUnwrap(windows().first { $0 != sheet }, "didn't ask, nested: \(nested)")
                XCTAssertEqual(windows().count, 2)
                XCTAssertEqual(open?.wrappedValue, true)
                XCTAssertEqual(asking?.wrappedValue, true, "the content's own flag, nested: \(nested)")
                try click("Discard 3", in: question)
                XCTAssertEqual(windows(), [], "nested: \(nested)")
                XCTAssertEqual(open?.wrappedValue, false)
                XCTAssertEqual(log, ["discard 3", "dismissed"])
            }
        }
    }

    /// Keep leaves the sheet open, with its state, and it asks again.
    func testKeep() throws {
        for nested in [false, true] {
            try withSheet(nested: nested) { sheet in
                edits?.wrappedValue = 2
                settleWindows(atLeast: 0.1)
                for _ in 0..<2 {
                    gtk_window_close(windowPointer(sheet))
                    settleWindows(atLeast: 0.1)
                    let question = try XCTUnwrap(windows().first { $0 != sheet }, "didn't ask, nested: \(nested)")
                    try click("Keep", in: question)
                    XCTAssertEqual(windows(), [sheet])
                    XCTAssertEqual(asking?.wrappedValue, false)
                    XCTAssertEqual(edits?.wrappedValue, 2)
                }
                XCTAssertEqual(open?.wrappedValue, true)
                XCTAssertEqual(log, [])
            }
        }
    }

    /// `dismiss()` in the content asks too.
    func testDismissAction() throws {
        try withSheet(nested: true) { sheet in
            dismissAction?()
            settleWindows(atLeast: 0.1)
            XCTAssertEqual(windows().count, 2)
            XCTAssertEqual(open?.wrappedValue, true)
        }
    }

    /// Without the modifier in the body now, it closes without asking.
    func testNothingToAsk() throws {
        try withSheet(nested: true) { sheet in
            asks?.wrappedValue = false
            settleWindows(atLeast: 0.1)
            gtk_window_close(windowPointer(sheet))
            settleWindows(atLeast: 0.1)
            XCTAssertEqual(windows(), [])
            XCTAssertEqual(open?.wrappedValue, false)
            XCTAssertEqual(log, ["dismissed"])
        }
    }

    private func withSheet(nested: Bool, _ body: (Widget) throws -> Void) throws {
        (open, edits, asks, asking, log) = (nil, nil, nil, nil, [])
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Presenter(nested: nested))))
        gtk_window_present(windowPointer(window))
        settleWindows(atLeast: 0.1)
        open?.wrappedValue = true
        settleWindows(atLeast: 0.1)
        defer {
            gtk_window_destroy(windowPointer(window))
            settleWindows(atLeast: 0.1)
            windows().forEach { gtk_window_destroy(windowPointer($0)) }
        }
        try body(try XCTUnwrap(windows().first, "no sheet"))
    }

    private func click(_ label: String, in window: Widget) throws {
        func find(_ widget: Widget) -> Widget? {
            if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkButton",
               let text = gtk_button_get_label(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkButton.self)),
               String(cString: text) == label { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let c = child {
                if let found = find(c) { return found }
                child = gtk_widget_get_next_sibling(c)
            }
            return nil
        }
        let button = try XCTUnwrap(find(window), "no button \(label)")
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
        settleWindows(atLeast: 0.1)
    }

    /// The windows opened from another one, in order.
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
nonisolated(unsafe) private var edits: Binding<Int>?
nonisolated(unsafe) private var asks: Binding<Bool>?
nonisolated(unsafe) private var asking: Binding<Bool>?
nonisolated(unsafe) private var dismissAction: DismissAction?
nonisolated(unsafe) private var log: [String] = []

/// Only from a build: a describe pass evaluates copies.
private var isBuilding: Bool { gtkCurrentPassLifecycle()?.recorder.isInPass == true }

private struct Presenter: View {
    let nested: Bool
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        if isBuilding { open = $isOpen }
        return Text("presenter").sheet(isPresented: $isOpen, onDismiss: { log.append("dismissed") }) {
            if nested { VStack { Text("editor"); Wrapper() } } else { Editor() }
        }
    }
}

private struct Wrapper: View {
    var body: some View { Editor() }
}

private struct Editor: View {
    @SwiftOpenUI.State private var count = 0
    @SwiftOpenUI.State private var shows = true
    @SwiftOpenUI.State private var isAsking = false
    @Environment(\.dismiss) private var dismiss

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        let _ = { if isBuilding { (edits, asks, asking, dismissAction) = ($count, $shows, $isAsking, dismiss) } }()
        let count = count
        if shows {
            Text("edits \(count)").dismissalConfirmationDialog("Discard \(count) edits?", shouldPresent: $isAsking, actions: [
                AlertButton("Discard \(count)", role: .destructive) { log.append("discard \(count)") },
                AlertButton("Keep", role: .cancel),
            ])
        } else {
            Text("saved")
        }
    }
}
