import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// What a view has open while its tab isn't shown, or its page is covered. As
/// measured in SwiftUI on macOS 27.3.1. Sheets in tabs: GTK4SheetInTabTests.
/// Real mapped windows.
final class GTK4PresentationFollowsPageTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
    }

    // MARK: Alerts, confirmation dialogs and popovers in a tab

    func testWaitsForItsTab() {
        for kind in Kind.dismissed {
            for shownBefore in [false, true] {
                with(Tabs(kind: kind)) { root in
                    let name = "\(kind), shown before: \(shownBefore)"
                    if shownBefore { select(root, 1); select(root, 0) }
                    set(true)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    // Rebuilding the presenting view changes nothing.
                    count?.wrappedValue += 1
                    settle()
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    select(root, 1)
                    XCTAssertEqual(shown(root), 1, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    set(false)
                    XCTAssertEqual(shown(root), 0, name)
                }
            }
        }
    }

    /// Unlike a sheet, it is dismissed, so it doesn't come back.
    func testLeavingItsTabDismissesIt() {
        for kind in Kind.dismissed {
            with(Tabs(kind: kind)) { root in
                select(root, 1)
                set(true)
                XCTAssertEqual(shown(root), 1, "\(kind)")
                select(root, 0)
                XCTAssertEqual(shown(root), 0, "\(kind)")
                XCTAssertEqual(open?.wrappedValue, false, "\(kind)")
                select(root, 1)
                XCTAssertEqual(shown(root), 0, "\(kind)")
                // No button's action ran, not even the cancel button's.
                XCTAssertEqual(log, [], "\(kind)")
                set(true)
                XCTAssertEqual(shown(root), 1, "\(kind) again")
            }
        }
    }

    func testNoLongerWanted() {
        for kind in Kind.dismissed {
            with(Tabs(kind: kind)) { root in
                set(true)
                set(false)
                select(root, 1)
                XCTAssertEqual(shown(root), 0, "\(kind)")
            }
        }
    }

    // MARK: A sheet of a navigation page

    func testPushingAPageClosesItsSheet() {
        for kind in Kind.sheets {
            for way in Way.allCases {
                with(Pages(kind: kind, hasPath: way == .path)) { root in
                    let name = "\(kind), \(way)"
                    set(true)
                    XCTAssertEqual(shown(root), 1, name)
                    state?.wrappedValue = 5
                    settle()
                    XCTAssertEqual(sheetText(), "state 5", name)
                    push(way)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    XCTAssertEqual(log, ["dismissed"], name)
                    pop(way)
                    XCTAssertEqual(shown(root), 1, name)
                    XCTAssertEqual(sheetText(), "state 0", name)
                    XCTAssertEqual(log, ["dismissed"], name)
                    set(false)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(log, ["dismissed", "dismissed"], name)
                }
            }
        }
    }

    func testWaitsForItsPage() {
        for kind in Kind.sheets {
            for way in Way.allCases {
                with(Pages(kind: kind, hasPath: way == .path)) { root in
                    let name = "\(kind), \(way)"
                    push(way)
                    set(true)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    // Another page over it, and back.
                    push(way)
                    pop(way)
                    XCTAssertEqual(shown(root), 0, name)
                    pop(way)
                    XCTAssertEqual(shown(root), 1, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    XCTAssertEqual(log, [], name)
                }
            }
        }
    }

    /// Set back while its page is covered: it doesn't open.
    func testNoLongerWantedOnItsPage() {
        for way in Way.allCases {
            with(Pages(kind: .sheet, hasPath: way == .path)) { root in
                push(way)
                set(true)
                set(false)
                pop(way)
                XCTAssertEqual(shown(root), 0, "\(way)")
                XCTAssertEqual(log, [], "\(way)")
            }
        }
    }

    // MARK: Alerts, confirmation dialogs and popovers of a navigation page

    func testPushingAPageDismissesIt() {
        for kind in Kind.dismissed {
            for way in Way.allCases {
                with(Pages(kind: kind, hasPath: way == .path)) { root in
                    let name = "\(kind), \(way)"
                    set(true)
                    XCTAssertEqual(shown(root), 1, name)
                    push(way)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, false, name)
                    pop(way)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(log, [], name)
                    set(true)
                    XCTAssertEqual(shown(root), 1, "\(name) again")
                }
            }
        }
    }

    func testItWaitsForItsPage() {
        for kind in Kind.dismissed {
            for way in Way.allCases {
                with(Pages(kind: kind, hasPath: way == .path)) { root in
                    let name = "\(kind), \(way)"
                    push(way)
                    set(true)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    // Another page over it, and back.
                    push(way)
                    pop(way)
                    XCTAssertEqual(shown(root), 0, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    pop(way)
                    XCTAssertEqual(shown(root), 1, name)
                    XCTAssertEqual(open?.wrappedValue, true, name)
                    XCTAssertEqual(log, [], name)
                }
            }
        }
    }

    // MARK: - Helpers

    private func with<V: View>(_ view: V, _ body: (Widget) -> Void) {
        (open, count, state, path, navigate, log) = (nil, nil, nil, nil, nil, [])
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 400, 300)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        settle()
        body(window)
        gtk_window_destroy(windowPointer(window))
        settle()
        windows().forEach { gtk_window_destroy(windowPointer($0)) }
    }

    private func settle(_ seconds: TimeInterval = 0.1) { settleWindows(atLeast: seconds) }

    private func set(_ value: Bool) {
        open?.wrappedValue = value
        settle()
    }

    // Longer than the slide: a rebuilt stack slides only after some frames,
    // or after 0.5 s where none are drawn.
    private func push(_ way: Way) {
        if way == .path { path?.wrappedValue.append(1) } else { navigate?.push(1) }
        settle(0.9)
    }

    private func pop(_ way: Way) {
        if way == .path { path?.wrappedValue.removeLast() } else { navigate?.pop() }
        settle(0.9)
    }

    private func select(_ window: Widget, _ index: Int) {
        guard let stack = all(window, { typeName($0) == "GtkStack" }).first,
              var page = gtk_widget_get_first_child(stack) else { return XCTFail("no tabs") }
        for _ in 0..<index { page = gtk_widget_get_next_sibling(page) }
        gtk_stack_set_visible_child(OpaquePointer(stack), page)
        settle(0.3)
    }

    private func typeName(_ widget: Widget) -> String {
        String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    }

    private func all(_ widget: Widget, _ matches: (Widget) -> Bool) -> [Widget] {
        var found = matches(widget) ? [widget] : []
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            found += all(c, matches)
            child = gtk_widget_get_next_sibling(c)
        }
        return found
    }

    /// How many windows opened from another one and popovers are on screen.
    private func shown(_ root: Widget) -> Int {
        windows().count + all(root) { typeName($0) == "GtkPopover" && gtk_widget_get_mapped($0) != 0 }.count
    }

    private func windows() -> [Widget] {
        let list = gtk_window_get_toplevels()!
        return (0..<g_list_model_get_n_items(list)).compactMap { i in
            guard let item = g_list_model_get_item(list, i) else { return nil }
            defer { g_object_unref(item) }
            let window = item.assumingMemoryBound(to: GtkWidget.self)
            return gtk_window_get_transient_for(windowPointer(window)) == nil ? nil : window
        }
    }

    private func sheetText() -> String? {
        windows().first.flatMap { gtk_window_get_child(windowPointer($0)) }
            .flatMap { all($0) { gtk_swift_is_label($0) != 0 }.first }
            .flatMap { gtk_label_get_text(OpaquePointer($0)) }.map { String(cString: $0) }
    }
}

// MARK: - Fixtures

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private enum Kind {
    case alert, dialog, popover, sheet, itemSheet
    static let dismissed: [Kind] = [.alert, .dialog, .popover]
    static let sheets: [Kind] = [.sheet, .itemSheet]
}

/// How a page is pushed: through the app's path, or without one.
private enum Way: CaseIterable { case path, action }

private struct Item: Identifiable { let id = 1 }

nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var count: Binding<Int>?
nonisolated(unsafe) private var state: Binding<Int>?
nonisolated(unsafe) private var path: Binding<NavigationPath>?
nonisolated(unsafe) private var navigate: NavigateAction?
nonisolated(unsafe) private var log: [String] = []

private var isBuilding: Bool { gtkCurrentPassLifecycle()?.recorder.isInPass == true }

private struct Tabs: View {
    let kind: Kind
    var body: some View {
        TabView {
            Tab("One") { Text("one") }
            Tab("Two") { Presenter(kind: kind) }
        }
    }
}

private struct Pages: View {
    let kind: Kind
    let hasPath: Bool
    @SwiftOpenUI.State private var pages = NavigationPath()
    @SwiftOpenUI.ViewBuilder
    var body: some View {
        let _ = isBuilding ? (path = $pages) : ()
        if hasPath {
            NavigationStack(path: $pages) { root }
        } else {
            NavigationStack { root }
        }
    }

    private var root: some View {
        Presenter(kind: kind).navigationDestination(for: Int.self) { Text("page \($0)") }
    }
}

private struct Presenter: View {
    let kind: Kind
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var n = 0
    @Environment(\.navigate) private var action

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        let _ = isBuilding ? ((open, count, navigate) = ($isOpen, $n, action)) : ()
        let dismissed = { log.append("dismissed") }
        let buttons = [AlertButton("Go") { log.append("Go") }, AlertButton("Cancel", role: .cancel) { log.append("Cancel") }]
        switch kind {
        case .alert:
            Text("presenter \(n)").alert("Alert", isPresented: $isOpen, actions: buttons)
        case .dialog:
            Text("presenter \(n)").confirmationDialog("Dialog", isPresented: $isOpen, titleVisibility: .visible,
                                                      actions: buttons, message: "message")
        case .popover:
            Text("presenter \(n)").popover(isPresented: $isOpen) { Text("popover") }
        case .sheet:
            Text("presenter \(n)").sheet(isPresented: $isOpen, onDismiss: dismissed) { Stateful() }
        case .itemSheet:
            Text("presenter \(n)").sheet(
                item: Binding(get: { isOpen ? Item() : nil }, set: { isOpen = $0 != nil }), onDismiss: dismissed
            ) { _ in Stateful() }
        }
    }
}

private struct Stateful: View {
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        if isBuilding { state = $n }
        return Text("state \(n)")
    }
}
