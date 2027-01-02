import XCTest
import Foundation
import CGTK
import SwiftOpenUI
@testable import BackendGTK4

/// Only the first scene's window opens at launch; `openWindow(id:)` opens the
/// others. Real windows.
final class GTK4SceneLaunchTests: XCTestCase {
    /// The first app that registers becomes the process's default one, and
    /// later tests expect none.
    override func tearDown() {
        for (_, window) in allWindows() { gtk_window_destroy(window) }
        g_application_set_default(nil)
        super.tearDown()
    }

    private func launch(_ scene: some Scene) throws {
        try XCTSkipIf(gtk_init_check() == 0, "needs a display")
        // With an id of its own: on a session bus, only one app of a process
        // can register without one.
        let id = "org.swiftopenui.test.a" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let gtkApp = gtk_application_new(id, GApplicationFlags(rawValue: 0))!
        let application = UnsafeMutableRawPointer(gtkApp).assumingMemoryBound(to: GApplication.self)
        XCTAssertNotEqual(g_application_register(application, nil, nil), 0)
        gtkRenderScenes(of: scene, app: OpaquePointer(gtkApp))
    }

    /// This test's windows, by title.
    private func windows() -> [String: UnsafeMutablePointer<GtkWindow>] {
        Dictionary(allWindows(), uniquingKeysWith: { $1 })
    }

    private func allWindows() -> [(String, UnsafeMutablePointer<GtkWindow>)] {
        var found: [(String, UnsafeMutablePointer<GtkWindow>)] = []
        guard gtk_is_initialized() != 0 else { return found }
        let toplevels = gtk_window_get_toplevels()
        for i in 0..<g_list_model_get_n_items(toplevels) {
            guard let item = g_list_model_get_item(toplevels, i) else { continue }
            let window = item.assumingMemoryBound(to: GtkWindow.self)
            if let title = gtk_window_get_title(window).map({ String(cString: $0) }), title.hasPrefix("launch-") {
                found.append((title, window))
            }
            g_object_unref(item)
        }
        return found
    }

    private func window(_ name: String) -> SwiftOpenUI.Window<Text> {
        Window("launch-\(name)", id: "launch-\(name)") { Text(name) }
    }

    func testASecondWindowOpensOnlyWhenAsked() throws {
        try launch(TupleScene(WindowGroup("launch-group") { Text("group") }, window("second")))
        XCTAssertEqual(windows().keys.sorted(), ["launch-group"])
        GTK4WindowRegistry.shared.open(id: "launch-second")
        XCTAssertEqual(windows().keys.sorted(), ["launch-group", "launch-second"])
    }

    func testAWindowGroupAfterAWindowDoesNotOpen() throws {
        try launch(TupleScene(window("first"), WindowGroup("launch-group") { Text("group") }))
        XCTAssertEqual(windows().keys.sorted(), ["launch-first"])
    }

    func testAWindowGroupOpensANewWindowWithItsOwnStateEachTime() throws {
        try launch(WindowGroup("launch-group", id: "launch-group") { Counter() })
        XCTAssertEqual(counts(), ["count 0"])
        GTK4WindowRegistry.shared.open(id: "launch-group")
        XCTAssertEqual(counts(), ["count 0", "count 0"])

        let button = try XCTUnwrap(
            first("GtkButton", in: UnsafeMutableRawPointer(allWindows()[0].1).assumingMemoryBound(to: GtkWidget.self)))
        gtk_widget_activate(button)
        spin()
        XCTAssertEqual(counts().sorted(), ["count 0", "count 1"])

        // With all closed, as an app with a tray icon can be.
        for (_, window) in allWindows() { gtk_window_destroy(window) }
        XCTAssertEqual(counts(), [])
        GTK4WindowRegistry.shared.open(id: "launch-group")
        XCTAssertEqual(counts(), ["count 0"])
    }

    func testAWindowGroupThatDidNotOpenAtLaunchCanBeOpened() throws {
        try launch(TupleScene(window("first"), WindowGroup("launch-group", id: "launch-group") { Text("group") }))
        XCTAssertEqual(windows().keys.sorted(), ["launch-first"])
        GTK4WindowRegistry.shared.open(id: "launch-group")
        XCTAssertEqual(windows().keys.sorted(), ["launch-first", "launch-group"])
    }

    private struct Counter: View {
        @State private var count = 0
        var body: some View {
            VStack {
                Text("count \(count)")
                Button("Add") { count += 1 }
            }
        }
    }

    /// What each window's counter shows.
    private func counts() -> [String] {
        allWindows().flatMap { texts(in: UnsafeMutableRawPointer($0.1).assumingMemoryBound(to: GtkWidget.self)) }
            .filter { $0.hasPrefix("count") }
    }

    private func texts(in widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
        var found: [String] = []
        if isA(widget, "GtkLabel"), let text = gtk_label_get_text(OpaquePointer(widget)) {
            found.append(String(cString: text))
        }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            found += texts(in: current)
            child = gtk_widget_get_next_sibling(current)
        }
        return found
    }

    private func first(_ type: String, in widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
        if isA(widget, type) { return widget }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            // The title bar has buttons of its own.
            if !isA(current, "GtkHeaderBar"), let found = first(type, in: current) { return found }
            child = gtk_widget_get_next_sibling(current)
        }
        return nil
    }

    private func isA(_ widget: UnsafeMutablePointer<GtkWidget>, _ type: String) -> Bool {
        let instance = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self)
        return g_type_check_instance_is_a(instance, g_type_from_name(type)) != 0
    }

    private func spin() {
        let end = Date().addingTimeInterval(0.3)
        while Date() < end { _ = g_main_context_iteration(nil, 0) }
    }

    func testAPresentedWindowOpensInsteadOfTheFirst() throws {
        try launch(TupleScene(
            WindowGroup("launch-group") { Text("group") }, window("shown").defaultLaunchBehavior(.presented)))
        XCTAssertEqual(windows().keys.sorted(), ["launch-shown"])
    }
}
