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
        for (_, window) in windows() { gtk_window_destroy(window) }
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
        var found: [String: UnsafeMutablePointer<GtkWindow>] = [:]
        guard gtk_is_initialized() != 0 else { return found }
        let toplevels = gtk_window_get_toplevels()
        for i in 0..<g_list_model_get_n_items(toplevels) {
            guard let item = g_list_model_get_item(toplevels, i) else { continue }
            let window = item.assumingMemoryBound(to: GtkWindow.self)
            if let title = gtk_window_get_title(window).map({ String(cString: $0) }), title.hasPrefix("launch-") {
                found[title] = window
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

    func testAPresentedWindowOpensInsteadOfTheFirst() throws {
        try launch(TupleScene(
            WindowGroup("launch-group") { Text("group") }, window("shown").defaultLaunchBehavior(.presented)))
        XCTAssertEqual(windows().keys.sorted(), ["launch-shown"])
    }
}
