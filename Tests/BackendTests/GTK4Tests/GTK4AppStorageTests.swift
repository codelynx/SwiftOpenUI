import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `@AppStorage` on GTK4: a button that writes the value rebuilds every view
/// showing the key, also in another window, and the value is in the store.
/// Real mapped windows.
final class GTK4AppStorageTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        // The store is on disk: nothing may be left from an earlier run.
        testStore.removeObject(forKey: "count")
    }

    override func tearDown() {
        testStore.removePersistentDomain(forName: testSuiteName)
        _ = testStore.synchronize()
        super.tearDown()
    }

    func testButtonWriteRebuildsEveryViewShowingTheKey() throws {
        let (window, root) = try presented(VStack {
            Counter()
            CountLabel()
        })
        defer { close(window) }
        XCTAssertEqual(shownTexts(in: root).filter { $0.hasPrefix("count") }, ["count 0", "count 0"])

        let button = try XCTUnwrap(firstButton(in: root), "no button")
        gtk_widget_activate(button)
        spin()

        XCTAssertEqual(shownTexts(in: root).filter { $0.hasPrefix("count") }, ["count 1", "count 1"])
        XCTAssertEqual(testStore.integer(forKey: "count"), 1)
    }

    func testWriteInOneWindowRebuildsAViewInAnother() throws {
        let (counterWindow, counterRoot) = try presented(Counter())
        defer { close(counterWindow) }
        let (labelWindow, labelRoot) = try presented(CountLabel())
        defer { close(labelWindow) }
        XCTAssertEqual(shownTexts(in: labelRoot).filter { $0.hasPrefix("count") }, ["count 0"])

        let button = try XCTUnwrap(firstButton(in: counterRoot), "no button")
        gtk_widget_activate(button)
        spin()

        XCTAssertEqual(shownTexts(in: counterRoot).filter { $0.hasPrefix("count") }, ["count 1"])
        XCTAssertEqual(shownTexts(in: labelRoot).filter { $0.hasPrefix("count") }, ["count 1"],
                       "the other window shows the new value")
    }
}

// MARK: - Fixtures

private let testSuiteName = "GTK4AppStorageTests"
private let testStore = UserDefaults(suiteName: testSuiteName)!

private struct Counter: View {
    @AppStorage("count", store: testStore) var count = 0
    var body: some View {
        VStack {
            Text("count \(count)")
            Button("Add") { count += 1 }
        }
    }
}

private struct CountLabel: View {
    @AppStorage("count", store: testStore) var count = 0
    var body: some View { Text("count \(count)") }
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

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

private func labelText(_ widget: Widget) -> String? {
    guard gtk_swift_is_label(widget) != 0, let t = gtk_label_get_text(OpaquePointer(widget)) else { return nil }
    return String(cString: t)
}

/// The text of every mapped label.
private func shownTexts(in root: Widget) -> [String] {
    var texts: [String] = []
    walk(root) { w in
        if gtk_widget_get_mapped(w) != 0, let text = labelText(w) { texts.append(text) }
    }
    return texts
}

private func firstButton(in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { w in if found == nil, typeName(w) == "GtkButton" { found = w } }
    return found
}
