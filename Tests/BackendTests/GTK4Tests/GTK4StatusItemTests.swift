import XCTest
import Foundation
import CGTK
import SwiftOpenUI
@testable import BackendGTK4

final class GTK4StatusItemTests: XCTestCase {
    /// The first app that registers becomes the process's default one, and
    /// later tests expect none. The apps themselves stay: their items use them.
    override func tearDown() {
        g_application_set_default(nil)
        super.tearDown()
    }

    private func printed(_ value: OpaquePointer) -> String {
        g_variant_ref_sink(value)
        defer { g_variant_unref(value) }
        let text = g_variant_print(value, 0)!
        defer { g_free(text) }
        return String(cString: text)
    }

    /// With an id of its own: on a session bus, only one app of a process can
    /// register without one.
    private func makeApp() -> OpaquePointer {
        let id = "org.swiftopenui.test.a" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let gtkApp = gtk_application_new(id, GApplicationFlags(rawValue: 0))!
        let application = UnsafeMutableRawPointer(gtkApp).assumingMemoryBound(to: GApplication.self)
        XCTAssertNotEqual(g_application_register(application, nil, nil), 0)
        return OpaquePointer(gtkApp)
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
        let app = makeApp()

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

    func testSymbolIsWhiteWithADarkOutlineAndFits() {
        gtkRegisterBundledIconFonts()
        func alpha(_ bytes: [UInt8]) -> [UInt8] { stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] } }
        let star = gtkStatusSymbolBytes(systemImage: "star.fill")
        XCTAssertEqual(star.count, 64 * 64 * 4)
        let center = (32 * 64 + 32) * 4
        XCTAssertEqual(Array(star[center..<center + 4]), [255, 255, 255, 255])
        let isOutline = { (i: Int) in star[i] > 100 && star[i + 1] < 40 }
        XCTAssertTrue(stride(from: 0, to: star.count, by: 4).contains(where: isOutline))
        // Nothing is cut off: the edges are empty.
        let drawn = alpha(star)
        for i in 0..<64 {
            XCTAssertEqual([drawn[i], drawn[63 * 64 + i], drawn[i * 64], drawn[i * 64 + 63]], [0, 0, 0, 0])
        }
        // The outlined star is hollow, and another symbol draws differently.
        XCTAssertLessThan(alpha(gtkStatusSymbolBytes(systemImage: "star"))[32 * 64 + 32], 128)
        XCTAssertNotEqual(star, gtkStatusSymbolBytes(systemImage: "heart.fill"))
    }

    /// The item of an app, before it looks for a tray.
    private func makeItem(windowID: String) throws -> GTK4StatusItem {
        let app = makeApp()
        Window("Tray test", id: windowID) { Text("Hello") }
            .defaultLaunchBehavior(.suppressed)
            .gtkRender(app: app)
        return GTK4StatusItem(
            app: app, title: "Tray test", imagePath: "missing", systemImage: nil, index: 90,
            isWindowStyle: true, windowID: windowID, entries: { [] }
        )
    }

    func testATrayThatGoesAwayLaterOpensNoWindow() throws {
        try XCTSkipIf(gtk_init_check() == 0, "needs a display")
        let item = try makeItem(windowID: "tray-goes-away")
        item.trayAppeared()
        item.trayVanished()
        XCTAssertNil(GTK4WindowRegistry.shared.liveWindow(id: "tray-goes-away"))
        item.trayAppeared()
        XCTAssertNil(GTK4WindowRegistry.shared.liveWindow(id: "tray-goes-away"))
    }

    func testNoTrayAtLaunchOpensAWindow() throws {
        try XCTSkipIf(gtk_init_check() == 0, "needs a display")
        let item = try makeItem(windowID: "no-tray")
        item.trayVanished()
        let window = try XCTUnwrap(GTK4WindowRegistry.shared.liveWindow(id: "no-tray"))
        XCTAssertEqual(gtk_window_get_hide_on_close(window), 0)
        item.trayAppeared()
        XCTAssertEqual(gtk_window_get_hide_on_close(window), 1)
        gtk_window_destroy(window)
    }

    func testAMenuThatLooksTheSameHasNotChanged() {
        var menu = GTK4StatusMenu()
        var ran: [String] = []
        func entries(_ name: String) -> [MenuEntry] {
            [.item(title: "Open", isDisabled: false, action: { ran.append(name) })]
        }
        XCTAssertEqual(menu.update(entries("first")), .layout)
        XCTAssertEqual(menu.update(entries("second")), .none)
        XCTAssertEqual(menu.revision, 1)
        menu.action(for: 1)?()
        XCTAssertEqual(ran, ["second"])
    }

    func testIdsStayWhenOnlyTitlesAndDisabledStatesChange() {
        var menu = GTK4StatusMenu()
        XCTAssertEqual(menu.update([.item(title: "Count 0", isDisabled: true, action: {})]), .layout)
        XCTAssertNil(menu.action(for: 1))
        XCTAssertEqual(menu.update([.item(title: "Count 1", isDisabled: false, action: {})]), .rows([1]))
        XCTAssertEqual(menu.nodes[0]?.children, [1])
        XCTAssertEqual(menu.nodes[1]?.label, "Count 1")
        XCTAssertNotNil(menu.action(for: 1))
    }

    func testAnInsertedRowGivesNewIdsAndALateClickRunsItsOwnAction() {
        var menu = GTK4StatusMenu()
        var ran: [String] = []
        func item(_ title: String) -> MenuEntry { .item(title: title, isDisabled: false, action: { ran.append(title) }) }
        XCTAssertEqual(menu.update([item("First"), .divider, item("Last")]), .layout)
        XCTAssertEqual(menu.nodes[0]?.children, [1, 2, 3])
        XCTAssertEqual(menu.update([item("Extra"), item("First"), .divider, item("Last")]), .layout)
        XCTAssertEqual(menu.nodes[0]?.children, [4, 5, 6, 7])
        menu.action(for: 3)?()
        menu.action(for: 7)?()
        XCTAssertEqual(ran, ["Last", "Last"])
        // Back to three rows: still no id from before.
        XCTAssertEqual(menu.update([item("First"), .divider, item("Last")]), .layout)
        XCTAssertEqual(menu.nodes[0]?.children, [8, 9, 10])
        XCTAssertNil(menu.action(for: 3))
    }

    /// A tray that gets "children-display" again closes the open submenu.
    func testANewSubmenuTitleIsSentWithoutItsChildren() {
        var menu = GTK4StatusMenu()
        func more(_ title: String) -> MenuEntry {
            .submenu(title: title, isDisabled: false, entries: [.item(title: "About", isDisabled: false, action: {})])
        }
        XCTAssertEqual(menu.update([more("More 1")]), .layout)
        XCTAssertEqual(menu.update([more("More 2")]), .rows([1]))
        XCTAssertEqual(menu.revision, 1)
        XCTAssertEqual(printed(menu.rowUpdate([1])), "([(1, {'label': <'More 2'>, 'enabled': <true>})], [])")
    }

    func testLayout() {
        var menu = GTK4StatusMenu()
        XCTAssertEqual(menu.update([
            .item(title: "Open_it", isDisabled: false, action: {}),
            .divider,
            .submenu(title: "More", isDisabled: false, entries: [
                .item(title: "About", isDisabled: true, action: {})
            ]),
        ]), .layout)
        XCTAssertEqual(
            printed(menu.layout()),
            "(0, {'children-display': <'submenu'>}, ["
                + "<(1, {'label': <'Open__it'>, 'enabled': <true>}, @av [])>, "
                + "<(2, {'type': <'separator'>}, @av [])>, "
                + "<(3, {'label': <'More'>, 'enabled': <true>, 'children-display': <'submenu'>}, ["
                + "<(4, {'label': <'About'>, 'enabled': <false>}, @av [])>])>])"
        )
    }
}
