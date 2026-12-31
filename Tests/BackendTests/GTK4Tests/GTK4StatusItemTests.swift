import XCTest
import Foundation
import CGTK
import SwiftOpenUI
@testable import BackendGTK4

final class GTK4StatusItemTests: XCTestCase {
    private func printed(_ value: OpaquePointer) -> String {
        g_variant_ref_sink(value)
        defer { g_variant_unref(value) }
        let text = g_variant_print(value, 0)!
        defer { g_free(text) }
        return String(cString: text)
    }

    private func hasStatusWatcher() -> Bool {
        guard let bus = g_bus_get_sync(GBusType(rawValue: 2), nil, nil) else { return false }
        defer { g_object_unref(gpointer(bus)) }
        var name: OpaquePointer? = g_variant_new_string("org.kde.StatusNotifierWatcher")
        guard let reply = g_dbus_connection_call_sync(
            bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
            "NameHasOwner", g_variant_new_tuple(&name, 1), nil,
            GDBusCallFlags(rawValue: 0), -1, nil, nil
        ) else { return false }
        defer { g_variant_unref(reply) }
        let owned = g_variant_get_child_value(reply, 0)!
        defer { g_variant_unref(owned) }
        return g_variant_get_boolean(owned) != 0
    }

    func testWithoutWatcherEachExtraOfTheSameTitleGetsAWindow() throws {
        try XCTSkipIf(gtk_init_check() == 0, "needs a display")
        try XCTSkipIf(hasStatusWatcher(), "the session has a status notifier watcher")
        let gtkApp = gtk_application_new(nil, GApplicationFlags(rawValue: 0))!
        let application = UnsafeMutableRawPointer(gtkApp).assumingMemoryBound(to: GApplication.self)
        XCTAssertNotEqual(g_application_register(application, nil, nil), 0)
        let app = OpaquePointer(gtkApp)

        let menu = MenuBarExtra("Same title", image: "missing") { Button("Quit") {} }
        TupleScene(menu, menu.menuBarExtraStyle(.window)).gtkRender(app: app)

        let ids = ["MenuBarExtra.0.0", "MenuBarExtra.0.1"]
        let registry = GTK4WindowRegistry.shared
        let deadline = Date(timeIntervalSinceNow: 5)
        while ids.contains(where: { registry.liveWindow(id: $0) == nil }), Date() < deadline {
            g_main_context_iteration(nil, 0)
        }
        let windows = try ids.map { try XCTUnwrap(registry.liveWindow(id: $0)) }
        XCTAssertNotEqual(windows[0], windows[1])
        windows.forEach { gtk_window_destroy($0) }
    }

    func testLayout() {
        let nodes = gtkStatusMenuNodes([
            .item(title: "Open_it", isDisabled: false, action: {}),
            .divider,
            .submenu(title: "More", isDisabled: false, entries: [
                .item(title: "About", isDisabled: true, action: {})
            ]),
        ])
        XCTAssertEqual(
            printed(gtkStatusLayout(nodes, at: 0)),
            "(0, {'children-display': <'submenu'>}, ["
                + "<(1, {'label': <'Open__it'>}, @av [])>, "
                + "<(2, {'type': <'separator'>}, @av [])>, "
                + "<(3, {'label': <'More'>, 'children-display': <'submenu'>}, ["
                + "<(4, {'label': <'About'>, 'enabled': <false>}, @av [])>])>])"
        )
    }
}
