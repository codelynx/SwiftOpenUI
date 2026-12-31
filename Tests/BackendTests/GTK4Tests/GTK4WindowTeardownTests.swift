import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Destroying a window doesn't end the app, whatever is open in it or in its
/// sheets (#543). On Wayland it did, with a popover open in a sheet: the
/// compositor drops the sheet with the window it's attached to, and calls the
/// popover, still open, a protocol error. GDK then exits, so such a failure
/// ends the whole test run. Real mapped windows.
final class GTK4WindowTeardownTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    func testPopover() throws { try check(.popover) }
    func testBlockedPopover() throws { try check(.blockedPopover) }
    func testPopoverInAPopover() throws { try check(.nestedPopover) }
    func testMenu() throws { try check(.menu) }
    func testPicker() throws { try check(.picker) }
    func testContextMenu() throws { try check(.contextMenu) }

    /// `opened` in the window, a sheet, a sheet in a sheet and a cover, when
    /// the window goes, and when a rebuild takes the presenting view away.
    private func check(_ opened: Opened, line: UInt = #line) throws {
        for place in Place.allCases {
            for byRebuild in [false, true] {
                let name = "\(opened) in \(place), \(byRebuild ? "rebuild" : "window")"
                (flags, log) = ([:], [])
                let window = gtk_window_new()!
                gtk_window_set_default_size(windowPointer(window), 300, 200)
                gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Root(place: place, opened: opened))))
                gtk_window_present(windowPointer(window))
                spin()
                for sheet in place.sheets { set(sheet) }
                let last = try XCTUnwrap(windows().last, name, line: line)
                XCTAssertEqual(windows().count, place.sheets.count + 1, name, line: line)
                try open(opened, in: last)
                let popovers = all(opened == .contextMenu ? "GtkPopoverMenu" : "GtkPopover", in: last).filter { gtk_widget_get_mapped($0) != 0 }
                XCTAssertEqual(popovers.count, opened == .nestedPopover ? 2 : 1, "\(name): not open", line: line)
                XCTAssertEqual(log, [], name, line: line)

                if byRebuild { flags["shown"]?.wrappedValue = false } else { gtk_window_destroy(windowPointer(window)) }
                spin(); spin()
                XCTAssertEqual(windows().count, byRebuild ? 1 : 0, name, line: line)
                XCTAssertEqual(log, place.log, name, line: line)
                // As without the popover: the app's flags aren't changed.
                for flag in place.sheets + opened.flags {
                    XCTAssertEqual(flags[flag]?.wrappedValue, true, "\(name): \(flag)", line: line)
                }
                if byRebuild { gtk_window_destroy(windowPointer(window)) }
                spin()
            }
        }
    }

    /// The window in front goes, not the popover's: that one stays open.
    func testAnotherWindow() throws {
        (flags, log) = ([:], [])
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(Root(place: .sheet, opened: .popover))))
        gtk_window_present(windowPointer(window))
        let other = gtk_window_new()!
        gtk_window_set_child(windowPointer(other), widgetFromOpaque(gtkRenderView(Text("other"))))
        gtk_window_present(windowPointer(other))
        spin()
        set("sheet")
        let sheet = try XCTUnwrap(windows().first { gtk_window_get_transient_for(windowPointer($0)) != nil })
        set("popover")
        gtk_window_destroy(windowPointer(other))
        spin()
        XCTAssertEqual(all("GtkPopover", in: sheet).filter { gtk_widget_get_mapped($0) != 0 }.count, 1)
        gtk_window_destroy(windowPointer(window))
        spin(); spin()
    }

    // MARK: - Helpers

    private func open(_ opened: Opened, in window: Widget) throws {
        switch opened {
        case .popover, .blockedPopover, .nestedPopover: opened.flags.forEach(set)
        case .menu:
            gtk_menu_button_popup(OpaquePointer(try XCTUnwrap(all("GtkMenuButton", in: window).first)))
        case .contextMenu: gtk_swift_popover_popup(try XCTUnwrap(all("GtkPopoverMenu", in: window).first))
        case .picker:
            let button = try XCTUnwrap(all("GtkDropDown", in: window).first.flatMap { all("GtkToggleButton", in: $0).first })
            gtk_toggle_button_set_active(UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkToggleButton.self), 1)
        }
        spin()
    }

    private func set(_ name: String) {
        flags[name]?.wrappedValue = true
        spin()
    }

    private func spin() { settleWindows(atLeast: 0.08) }

    /// All windows, each after the one it was opened from.
    private func windows() -> [Widget] {
        let list = gtk_window_get_toplevels()!
        let all = (0..<g_list_model_get_n_items(list)).compactMap { i -> Widget? in
            guard let item = g_list_model_get_item(list, i) else { return nil }
            defer { g_object_unref(item) }
            return item.assumingMemoryBound(to: GtkWidget.self)
        }
        func depth(_ window: Widget) -> Int {
            gtk_window_get_transient_for(windowPointer(window)).map {
                depth(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWidget.self)) + 1
            } ?? 0
        }
        return all.sorted { depth($0) < depth($1) }
    }

    private func all(_ type: String, in root: Widget) -> [Widget] {
        var found = gtkTestWidgetTypeName(root) == type ? [root] : []
        var child = gtk_widget_get_first_child(root)
        while let c = child { found += all(type, in: c); child = gtk_widget_get_next_sibling(c) }
        return found
    }
}

// MARK: - Fixtures

private typealias Widget = UnsafeMutablePointer<GtkWidget>

nonisolated(unsafe) private var flags: [String: Binding<Bool>] = [:]
nonisolated(unsafe) private var log: [String] = []

private func keep(_ name: String, _ binding: Binding<Bool>) {
    if gtkCurrentPassLifecycle()?.recorder.isInPass == true { flags[name] = binding }
}

private enum Opened {
    case popover, blockedPopover, nestedPopover, menu, picker, contextMenu
    var flags: [String] {
        switch self {
        case .popover, .blockedPopover: ["popover"]
        case .nestedPopover: ["popover", "inner popover"]
        case .menu, .picker, .contextMenu: []
        }
    }
}

private enum Place: CaseIterable {
    case window, sheet, sheetInSheet, cover
    var sheets: [String] {
        switch self {
        case .window: []
        case .sheet: ["sheet"]
        case .sheetInSheet: ["sheet", "inner sheet"]
        case .cover: ["cover"]
        }
    }
    /// The inner sheet's first, and before anything disappears.
    var log: [String] { sheets.reversed().map { "dismiss \($0)" } + ["disappear"] }
}

private struct Root: View {
    let place: Place
    let opened: Opened
    @SwiftOpenUI.State private var shown = true
    @ViewBuilder var body: some View {
        let _ = keep("shown", $shown)
        VStack {
            Text("root")
            if shown {
                switch place {
                case .window: Content(opened: opened)
                case .sheet: Presenting(name: "sheet", cover: false) { Content(opened: opened) }
                case .sheetInSheet:
                    Presenting(name: "sheet", cover: false) {
                        Presenting(name: "inner sheet", cover: false) { Content(opened: opened) }
                    }
                case .cover: Presenting(name: "cover", cover: true) { Content(opened: opened) }
                }
            }
        }
    }
}

private struct Presenting<V: View>: View {
    let name: String
    let cover: Bool
    @ViewBuilder let content: () -> V
    @SwiftOpenUI.State private var isOpen = false
    @ViewBuilder var body: some View {
        let _ = keep(name, $isOpen)
        let dismissed = { log.append("dismiss \(name)") }
        if cover {
            Text("under \(name)").fullScreenCover(isPresented: $isOpen, onDismiss: dismissed, content: content)
        } else {
            Text("under \(name)").sheet(isPresented: $isOpen, onDismiss: dismissed, content: content)
        }
    }
}

private struct Content: View {
    let opened: Opened
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var choice = 0
    @ViewBuilder var body: some View {
        let _ = keep("popover", $isOpen)
        VStack {
            switch opened {
            case .popover: anchor.popover(isPresented: $isOpen) { Text("popover") }
            case .blockedPopover: anchor.popover(isPresented: $isOpen) { Text("popover").interactiveDismissDisabled() }
            case .nestedPopover: anchor.popover(isPresented: $isOpen) { InnerPopover() }
            case .contextMenu: anchor.contextMenu { MenuItem("item") {} }
            case .menu: Menu("menu") { Button("item") {} }
            case .picker: Picker("picker", selection: $choice) { Text("one").tag(0); Text("two").tag(1) }
            }
        }
        .onDisappear { log.append("disappear") }
    }
}

/// Not at the top of a cover: GNOME keeps popovers off its top bar's place, and
/// GTK closes one that gets less room than it needs.
private var anchor: some View { Text("content").padding(40) }

private struct InnerPopover: View {
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        keep("inner popover", $isOpen)
        return Text("popover").popover(isPresented: $isOpen) { Text("inner") }
    }
}
