import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A sheet presented from a tab that isn't shown waits for it, and leaving the
/// tab closes it; `isPresented` stays true. As measured in SwiftUI on macOS
/// 27.3.1. Real mapped windows.
final class GTK4SheetInTabTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    func testWaitsForItsTab() {
        for place in Place.allCases {
            for shownBefore in [false, true] {
                with(place) { root in
                    let name = "\(place), shown before: \(shownBefore)"
                    if shownBefore { select(root, 1); select(root, 0) }
                    set(true)
                    XCTAssertEqual(texts(), [], name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    // Rebuilding the presenting view changes nothing.
                    count?.wrappedValue = 3
                    settle()
                    XCTAssertEqual(texts(), [], name)
                    select(root, 1)
                    XCTAssertEqual(texts(), ["sheet 3"], name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    XCTAssertEqual(log, [], name)
                    set(false)
                    XCTAssertEqual(texts(), [], name)
                    XCTAssertEqual(log, ["dismissed"], name)
                }
            }
        }
    }

    /// Our choice, not measured: `onDismiss` runs, and it opens again.
    func testLeavingItsTabClosesIt() {
        for place in Place.allCases {
            with(place) { root in
                select(root, 1)
                set(true)
                XCTAssertEqual(texts(), ["sheet 0"], "\(place)")
                select(root, 0)
                XCTAssertEqual(texts(), [], "\(place)")
                XCTAssertEqual(open?.wrappedValue, true, "\(place)")
                XCTAssertEqual(log, ["dismissed"], "\(place)")
                select(root, 1)
                XCTAssertEqual(texts(), ["sheet 0"], "\(place)")
                XCTAssertEqual(log, ["dismissed"], "\(place)")
                // Closed by the user as usual.
                windows().forEach { gtk_window_close(windowPointer($0)) }
                settle()
                XCTAssertEqual(open?.wrappedValue, false, "\(place)")
                XCTAssertEqual(log, ["dismissed", "dismissed"], "\(place)")
            }
        }
    }

    /// Set back, or its presenter gone, while it waits: it doesn't open.
    func testNoLongerWanted() {
        for place in Place.allCases {
            with(place) { root in
                set(true)
                set(false)
                select(root, 1)
                XCTAssertEqual(texts(), [], "\(place)")
                XCTAssertEqual(log, [], "\(place)")
            }
            with(place) { root in
                set(true)
                present?.wrappedValue = false
                settle()
                select(root, 1)
                XCTAssertEqual(texts(), [], "\(place)")
                XCTAssertEqual(log, [], "\(place)")
            }
        }
    }

    // MARK: - Helpers

    private func with(_ place: Place, _ body: (Widget) -> Void) {
        (open, count, present, log) = (nil, nil, nil, [])
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Tabs(place: place))))
        gtk_window_present(windowPointer(window))
        settle()
        body(window)
        gtk_window_destroy(windowPointer(window))
        settle()
        windows().forEach { gtk_window_destroy(windowPointer($0)) }
    }

    private func settle() { settleWindows(atLeast: 0.1) }

    private func set(_ value: Bool) {
        open?.wrappedValue = value
        settle()
    }

    /// Show a tab, of the outermost tabs.
    private func select(_ window: Widget, _ index: Int) {
        guard let stack = first(window, { String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkStack" }),
              var page = gtk_widget_get_first_child(stack) else { return XCTFail("no tabs") }
        for _ in 0..<index { page = gtk_widget_get_next_sibling(page) }
        gtk_stack_set_visible_child(OpaquePointer(stack), page)
        settle()
    }

    private func first(_ widget: Widget, _ matches: (Widget) -> Bool) -> Widget? {
        if matches(widget) { return widget }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            if let found = first(c, matches) { return found }
            child = gtk_widget_get_next_sibling(c)
        }
        return nil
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

    /// The text of each open sheet.
    private func texts() -> [String] {
        windows().map { window in
            gtk_window_get_child(windowPointer(window))
                .flatMap { first($0) { gtk_swift_is_label($0) != 0 } }
                .flatMap { gtk_label_get_text(OpaquePointer($0)) }
                .map { String(cString: $0) } ?? "?"
        }
    }
}

// MARK: - Fixtures

private typealias Widget = UnsafeMutablePointer<GtkWidget>

/// The view with the sheet is in the second tab: in a view of its own; right
/// in the body of the view with the tabs, so that every change makes them
/// again; or in the shown tab of tabs in that tab. Or its sheet has an item.
private enum Place: CaseIterable { case child, sameBody, nested, item }

private struct Item: Identifiable { let id = 1 }

nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var count: Binding<Int>?
nonisolated(unsafe) private var present: Binding<Bool>?
nonisolated(unsafe) private var log: [String] = []

private var isBuilding: Bool { gtkCurrentPassLifecycle()?.recorder.isInPass == true }

private struct Tabs: View {
    let place: Place
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isPresent = true

    var body: some View {
        if isBuilding {
            present = $isPresent
            if place == .sameBody { (open, count) = ($isOpen, $n) }
        }
        return TabView {
            Tab("One") { Text("one") }
            Tab("Two") {
                VStack {
                    if isPresent {
                        switch place {
                        case .child, .item: Presenter(byItem: place == .item)
                        case .sameBody: presenter(isOpen: $isOpen, n: n)
                        case .nested: TabView { Tab("Inner") { Presenter(byItem: false) } }
                        }
                    }
                }
            }
        }
    }
}

private struct Presenter: View {
    let byItem: Bool
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        if isBuilding { (open, count) = ($isOpen, $n) }
        return VStack {
            if byItem {
                Text("two").sheet(
                    item: Binding(get: { isOpen ? Item() : nil }, set: { isOpen = $0 != nil }),
                    onDismiss: { log.append("dismissed") }
                ) { _ in Text("sheet \(n)") }
            } else {
                presenter(isOpen: $isOpen, n: n)
            }
        }
    }
}

private func presenter(isOpen: Binding<Bool>, n: Int) -> some View {
    Text("two").sheet(isPresented: isOpen, onDismiss: { log.append("dismissed") }) { Text("sheet \(n)") }
}
