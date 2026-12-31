import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.sheet(item:)` whose item changes to another one goes on in the same
/// window, as measured in SwiftUI on macOS 27.3.1: the content shows the new
/// item and keeps its state, and nothing is dismissed. Real mapped windows.
final class GTK4ItemSheetTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
        (item, count, dismissAction, log) = (nil, nil, nil, [])
    }

    func testAnotherItemKeepsTheSheet() throws {
        try withPresenter {
            set(Item(id: 1))
            XCTAssertEqual(texts(), ["item 1, count 0"])
            count?.wrappedValue = 5
            settleWindows(atLeast: 0.1)
            let window = try XCTUnwrap(windows().first)
            XCTAssertEqual(log, ["appear 1"])
            for id in [2, 3, 1] {
                set(Item(id: id))
                XCTAssertEqual(windows(), [window], "another window")
                XCTAssertEqual(texts(), ["item \(id), count 5"])
                XCTAssertEqual(log, ["appear 1"])
            }
            set(nil)
            XCTAssertEqual(windows(), [])
            XCTAssertEqual(log, ["appear 1", "dismissed", "disappear"])
            // A new sheet, with new state.
            set(Item(id: 2))
            XCTAssertEqual(texts(), ["item 2, count 0"])
        }
    }

    /// Closed by its content or the user after the item changed.
    func testClosedAfterAnotherItem() throws {
        for byUser in [false, true] {
            log = []
            try withPresenter {
                set(Item(id: 1))
                set(Item(id: 2))
                if byUser {
                    gtk_window_close(windowPointer(try XCTUnwrap(windows().first)))
                } else {
                    dismissAction?()
                }
                settleWindows(atLeast: 0.1)
                XCTAssertEqual(windows(), [])
                XCTAssertNil(item?.wrappedValue)
                XCTAssertEqual(log.filter { $0 == "dismissed" }.count, 1)
            }
        }
    }

    /// Changed before the main loop made the window: one sheet, for the last.
    func testChangedBeforeItsWindowIsMade() throws {
        try withPresenter {
            item?.wrappedValue = Item(id: 1)
            // Rendered, with the window still to be made.
            while windows().isEmpty, renders < 2 { g_main_context_iteration(nil, 0) }
            set(Item(id: 2))
            XCTAssertEqual(windows().count, 1)
            XCTAssertEqual(texts(), ["item 2, count 0"])
            XCTAssertFalse(log.contains("dismissed"))
        }
    }

    private func withPresenter(_ body: () throws -> Void) throws {
        renders = 0
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Presenter())))
        gtk_window_present(windowPointer(window))
        settleWindows(atLeast: 0.1)
        defer {
            gtk_window_destroy(windowPointer(window))
            settleWindows(atLeast: 0.1)
            windows().forEach { gtk_window_destroy(windowPointer($0)) }
        }
        try body()
    }

    private func set(_ new: Item?) {
        item?.wrappedValue = new
        settleWindows(atLeast: 0.1)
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

    /// The labels in the sheets' content.
    private func texts() -> [String] {
        var found: [String] = []
        func walk(_ widget: Widget) {
            if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
                found.append(String(cString: text))
            }
            var child = gtk_widget_get_first_child(widget)
            while let c = child { walk(c); child = gtk_widget_get_next_sibling(c) }
        }
        windows().compactMap { gtk_window_get_child(windowPointer($0)) }.forEach(walk)
        return found
    }
}

// MARK: - Fixtures

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct Item: Identifiable { let id: Int }

nonisolated(unsafe) private var item: Binding<Item?>?
nonisolated(unsafe) private var count: Binding<Int>?
nonisolated(unsafe) private var dismissAction: DismissAction?
nonisolated(unsafe) private var log: [String] = []
nonisolated(unsafe) private var renders = 0

/// Only from a build: a describe pass evaluates copies.
private var isBuilding: Bool { gtkCurrentPassLifecycle()?.recorder.isInPass == true }

private struct Presenter: View {
    @SwiftOpenUI.State private var current: Item?
    var body: some View {
        if isBuilding {
            item = $current
            renders += 1
        }
        return Text("presenter").sheet(item: $current, onDismiss: { log.append("dismissed") }) { Shown(id: $0.id) }
    }
}

private struct Shown: View {
    let id: Int
    @SwiftOpenUI.State private var n = 0
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if isBuilding { (count, dismissAction) = ($n, dismiss) }
        return Text("item \(id), count \(n)")
            .onAppear { log.append("appear \(id)") }
            .onDisappear { log.append("disappear") }
    }
}
