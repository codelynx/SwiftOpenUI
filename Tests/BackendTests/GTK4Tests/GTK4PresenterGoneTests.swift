import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// What a view has open closes when the view goes, and only then: a sheet,
/// cover, alert or dialog used to stay open with no owner, and the view
/// opened a second one if it came back. Closing a sheet or cover closes
/// what was opened from inside it. Real mapped windows.
final class GTK4PresenterGoneTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
        flags = [:]
        count = nil
        path = nil
        log = []
    }

    func testSheetClosesWithItsPresenter() { assertClosesWithPresenter(.sheet) }
    func testItemSheetClosesWithItsPresenter() { assertClosesWithPresenter(.itemSheet) }
    func testCoverClosesWithItsPresenter() { assertClosesWithPresenter(.cover) }
    func testAlertClosesWithItsPresenter() { assertClosesWithPresenter(.alert) }
    func testDialogClosesWithItsPresenter() { assertClosesWithPresenter(.dialog) }

    private func assertClosesWithPresenter(_ kind: Kind, line: UInt = #line) {
        for lazy in [false, true] {
            log = []
            flags = [:]
            let window = show(Removable(kind: kind, lazy: lazy))
            set("open", true)
            let first = open()
            XCTAssertEqual(first.count, 1, "\(kind), lazy \(lazy): not presented", line: line)
            count?.wrappedValue += 1
            spin()
            XCTAssertEqual(open(), first, "\(kind), lazy \(lazy): not kept by a rebuild", line: line)
            XCTAssertEqual(log, [], line: line)
            set("present", false)
            XCTAssertEqual(open().count, 0, "\(kind), lazy \(lazy): open with no owner", line: line)
            XCTAssertEqual(log, kind.hasOnDismiss ? ["dismiss S"] : [], "\(kind), lazy \(lazy)", line: line)
            XCTAssertEqual(flags["open"]?.wrappedValue, true, line: line)
            set("present", true)
            XCTAssertEqual(open().count, 1, "\(kind), lazy \(lazy): not presented once", line: line)
            set("open", false)
            XCTAssertEqual(open().count, 0, "\(kind), lazy \(lazy): not dismissed", line: line)
            close(window)
        }
    }

    /// Gone before the main loop made its window: none is made.
    func testPresenterGoneBeforeItsWindowIsMade() {
        for kind in [Kind.sheet, .itemSheet, .alert, .dialog] {
            flags = [:]
            log = []
            let window = show(Removable(kind: kind, lazy: false))
            flags["open"]?.wrappedValue = true
            flags["present"]?.wrappedValue = false
            spin()
            XCTAssertEqual(open().count, 0, "\(kind)")
            XCTAssertEqual(log, [], "\(kind)")
            close(window)
        }
    }

    /// The window it was opened from closes.
    func testClosesWithItsWindow() {
        for kind in Kind.allCases {
            flags = [:]
            let window = show(Removable(kind: kind, lazy: false))
            set("open", true)
            XCTAssertEqual(open().count, 1, "\(kind)")
            close(window)
            XCTAssertEqual(open().count, 0, "\(kind)")
        }
    }

    /// Something else destroyed the window: closing it again doesn't use the
    /// pointer, which another window may have by then.
    func testWindowDestroyedByOthersIsForgotten() {
        for kind in Kind.allCases {
            flags = [:]
            let window = show(Removable(kind: kind, lazy: false))
            set("open", true)
            open().forEach { gtk_window_destroy(windowPointer($0)) }
            let others = (0..<20).map { _ in gtk_window_new()! }
            others.forEach { gtk_window_present(windowPointer($0)) }
            set("present", false)
            let list = gtk_window_get_toplevels()!
            let left = (0..<g_list_model_get_n_items(list)).compactMap { i -> UnsafeMutableRawPointer? in
                guard let item = g_list_model_get_item(list, i) else { return nil }
                g_object_unref(item)
                return item
            }
            XCTAssertTrue(others.allSatisfy { left.contains(UnsafeMutableRawPointer($0)) }, "\(kind): closed another window")
            others.filter { left.contains(UnsafeMutableRawPointer($0)) }.forEach { gtk_window_destroy(windowPointer($0)) }
            close(window)
        }
    }

    func testClosingASheetClosesWhatIsOpenInIt() { assertClosesInner(outer: .sheet) }
    func testClosingAnItemSheetClosesWhatIsOpenInIt() { assertClosesInner(outer: .itemSheet) }
    func testClosingACoverClosesWhatIsOpenInIt() { assertClosesInner(outer: .cover) }

    private func assertClosesInner(outer: Kind) {
        for inner in Kind.allCases {
            for closing in Closing.allCases {
                let name = "\(inner) in \(outer), by \(closing)"
                flags = [:]
                log = []
                let window = show(Outer(kind: outer, inner: inner))
                set("outer", true)
                let first = open()
                XCTAssertEqual(first.count, 1, name)
                set("inner", true)
                XCTAssertEqual(open().count, 2, name)
                switch closing {
                case .user:
                    first.first.map { gtk_window_close(windowPointer($0)) }
                    spin()
                case .binding: set("outer", false)
                case .presenterGone: set("shown", false)
                }
                XCTAssertEqual(open().count, 0, name)
                XCTAssertEqual(flags["outer"]?.wrappedValue, closing == .presenterGone, name)
                // The inner one's first, as in SwiftUI, and both before
                // anything disappears.
                XCTAssertEqual(log, inner.hasOnDismiss ? ["dismiss S", "dismiss A", "disappear"] : ["dismiss A", "disappear"], name)
                close(window)
            }
        }
    }

    /// Any number of them, also from a lazy row: innermost first.
    func testDismissesFromTheInside() {
        for closing in Closing.allCases {
            flags = [:]
            log = []
            let window = show(Nested(level: 0))
            for level in 0..<4 { set("level \(level)", true) }
            XCTAssertEqual(open().count, 4, "\(closing)")
            switch closing {
            case .user:
                open().first { gtk_window_get_transient_for(windowPointer($0)) == windowPointer(window) }
                    .map { gtk_window_close(windowPointer($0)) }
                spin()
            case .binding: set("level 0", false)
            case .presenterGone: gtk_window_set_child(windowPointer(window), nil); spin()
            }
            XCTAssertEqual(open().count, 0, "\(closing)")
            XCTAssertEqual(log, ["dismiss 3", "dismiss 2", "dismiss 1", "dismiss 0"], "\(closing)")
            close(window)
        }
    }

    /// Closing the inner one leaves the outer one open.
    func testClosingTheInnerPresentationKeepsTheOuter() {
        for outer in [Kind.sheet, .cover] {
            flags = [:]
            log = []
            let window = show(Outer(kind: outer, inner: .sheet))
            set("outer", true)
            let first = open()
            set("inner", true)
            set("inner", false)
            XCTAssertEqual(open(), first, "\(outer)")
            XCTAssertEqual(log, ["dismiss S"], "\(outer)")
            close(window)
        }
    }

    /// A presenter that isn't shown but isn't gone keeps what it has open.
    func testKeptWhileItsTabOrPageIsHidden() {
        for kind in Kind.allCases {
            // A sheet goes with its tab: GTK4SheetInTabTests.
            for inTab in kind == .sheet || kind == .itemSheet ? [false] : [true, false] {
                let name = "\(kind), \(inTab ? "tab" : "page")"
                flags = [:]
                log = []
                path = nil
                let window = show(Hiding(kind: kind, inTab: inTab))
                set("open", true)
                let first = open()
                XCTAssertEqual(first.count, 1, name)
                if inTab { selectTab(window, 1) } else { path?.wrappedValue.append(1) }
                spin()
                count?.wrappedValue += 1
                spin()
                XCTAssertEqual(open(), first, name)
                if inTab { selectTab(window, 0) } else { path?.wrappedValue.removeLast() }
                spin()
                XCTAssertEqual(open(), first, name)
                XCTAssertEqual(log, [], name)
                close(window)
            }
        }
    }

    /// The question a sheet asks before it closes goes with the sheet, and
    /// is asked again the next time.
    func testDismissalConfirmationClosesWithTheSheet() {
        let window = show(Removable(kind: .confirmingSheet, lazy: false))
        set("open", true)
        for flag in ["present", "open", "present"] {
            let sheet = open()
            XCTAssertEqual(sheet.count, 1)
            sheet.first.map { gtk_window_close(windowPointer($0)) }
            spin()
            XCTAssertEqual(open().count, 2, "no confirmation")
            XCTAssertEqual(flags["confirm"]?.wrappedValue, true)
            set(flag, false)
            XCTAssertEqual(open().count, 0, flag)
            XCTAssertEqual(flags["confirm"]?.wrappedValue, false, flag)
            set(flag, true)
        }
        close(window)
    }
}

// MARK: - Fixtures

private enum Kind: CaseIterable {
    case sheet, itemSheet, cover, alert, dialog, confirmingSheet
    static let allCases: [Kind] = [.sheet, .itemSheet, .cover, .alert, .dialog]
    var hasOnDismiss: Bool { self != .alert && self != .dialog }
}

private enum Closing: CaseIterable { case user, binding, presenterGone }

private struct Item: Identifiable { let id = 1 }

nonisolated(unsafe) private var flags: [String: Binding<Bool>] = [:]
nonisolated(unsafe) private var count: Binding<Int>?
nonisolated(unsafe) private var path: Binding<NavigationPath>?
nonisolated(unsafe) private var log: [String] = []

private func item(_ flag: Binding<Bool>) -> Binding<Item?> {
    Binding(get: { flag.wrappedValue ? Item() : nil }, set: { flag.wrappedValue = $0 != nil })
}

private struct Presenter: View {
    let kind: Kind
    let open: Binding<Bool>
    var confirm = Binding.constant(false)
    var body: some View { content }

    @SwiftOpenUI.ViewBuilder
    private var content: some View {
        let dismissed = { log.append("dismiss S") }
        switch kind {
        case .sheet:
            Text("presenter").sheet(isPresented: open, onDismiss: dismissed) { Text("shown") }
        case .itemSheet:
            Text("presenter").sheet(item: item(open), onDismiss: dismissed) { _ in Text("shown") }
        case .cover:
            Text("presenter").fullScreenCover(isPresented: open, onDismiss: dismissed) { Text("shown") }
        case .alert:
            Text("presenter").alert("Alert", isPresented: open, actions: [AlertButton("OK")], message: "shown")
        case .dialog:
            Text("presenter").confirmationDialog("Dialog", isPresented: open, titleVisibility: .visible,
                                                 actions: [AlertButton("OK")], message: "shown")
        case .confirmingSheet:
            Text("presenter").sheet(isPresented: open, onDismiss: dismissed) {
                Text("shown").dismissalConfirmationDialog(
                    "shown", shouldPresent: confirm, actions: [AlertButton("Discard")])
            }
        }
    }
}

private struct Removable: View {
    let kind: Kind
    let lazy: Bool
    @SwiftOpenUI.State private var present = true
    @SwiftOpenUI.State private var open = false
    @SwiftOpenUI.State private var confirm = false
    @SwiftOpenUI.State private var rebuilds = 0
    var body: some View {
        flags["confirm"] = $confirm
        flags["present"] = $present
        flags["open"] = $open
        count = $rebuilds
        let open = $open
        return VStack {
            ForEach(0..<rebuilds) { Text("rebuild \($0)") }
            if lazy {
                LazyVStack(Array((present ? 0 : 1)..<4)) { i in
                    if i == 0 { Presenter(kind: kind, open: open) } else { Text("row \(i)") }
                }
            } else if present {
                Presenter(kind: kind, open: open, confirm: $confirm)
            }
        }
    }
}

private struct Outer: View {
    let kind: Kind
    let inner: Kind
    @SwiftOpenUI.State private var open = false
    @SwiftOpenUI.State private var shown = true
    var body: some View {
        flags["outer"] = $open
        flags["shown"] = $shown
        return VStack { if shown { content } }
    }

    @SwiftOpenUI.ViewBuilder
    private var content: some View {
        let dismissed = { log.append("dismiss A") }
        switch kind {
        case .itemSheet:
            Text("outer").sheet(item: item($open), onDismiss: dismissed) { _ in Inner(kind: inner) }
        case .cover:
            Text("outer").fullScreenCover(isPresented: $open, onDismiss: dismissed) { Inner(kind: inner) }
        default:
            Text("outer").sheet(isPresented: $open, onDismiss: dismissed) { Inner(kind: inner) }
        }
    }
}

private struct Inner: View {
    let kind: Kind
    @SwiftOpenUI.State private var open = false
    var body: some View {
        flags["inner"] = $open
        return VStack {
            Text("shown").onDisappear { log.append("disappear") }
            Presenter(kind: kind, open: $open)
        }
    }
}

private struct Nested: View {
    let level: Int
    @SwiftOpenUI.State private var open = false
    var body: some View {
        if gtkCurrentPassLifecycle()?.recorder.isInPass == true { flags["level \(level)"] = $open }
        return VStack {
            if level == 1 {
                LazyVStack(Array(0..<2)) { i in if i == 0 { presenter } else { Text("row") } }
            } else {
                presenter
            }
        }
    }

    private var presenter: some View {
        Text(level == 0 ? "presenter" : "shown").sheet(isPresented: $open, onDismiss: { log.append("dismiss \(level)") }) {
            AnyView(level < 3 ? AnyView(Nested(level: level + 1)) : AnyView(Text("shown")))
        }
    }
}

private struct Hiding: View {
    let kind: Kind
    let inTab: Bool
    @SwiftOpenUI.State private var open = false
    @SwiftOpenUI.State private var rebuilds = 0
    @SwiftOpenUI.State private var pages = NavigationPath()
    var body: some View {
        flags["open"] = $open
        count = $rebuilds
        path = $pages
        return VStack {
            ForEach(0..<rebuilds) { Text("rebuild \($0)") }
            if inTab {
                TabView {
                    Tab("a") { Presenter(kind: kind, open: $open) }
                    Tab("b") { Text("other") }
                }
            } else {
                NavigationStack(path: $pages) {
                    Presenter(kind: kind, open: $open)
                        .navigationTitle("root")
                        .navigationDestination(for: Int.self) { Text("page \($0)") }
                }
            }
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func show<V: View>(_ view: V) -> Widget {
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 300, 300)
    gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
    gtk_window_present(windowPointer(window))
    spin()
    return window
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    spin()
    // Whatever a failed test left open.
    open().forEach { gtk_window_destroy(windowPointer($0)) }
}

private func set(_ name: String, _ value: Bool) {
    guard let flag = flags[name] else { return XCTFail("no \(name)") }
    flag.wrappedValue = value
    spin()
}

private func spin() {
    let end = Date().addingTimeInterval(0.1)
    while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
}

private func contains(_ widget: Widget, _ match: (Widget) -> Bool) -> Widget? {
    if match(widget) { return widget }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if let found = contains(c, match) { return found }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}

/// The open windows showing "shown", oldest first.
private func open() -> [Widget] {
    let list = gtk_window_get_toplevels()!
    return (0..<g_list_model_get_n_items(list)).compactMap { i in
        guard let raw = g_list_model_get_item(list, i) else { return nil }
        defer { g_object_unref(raw) }
        let window = raw.assumingMemoryBound(to: GtkWidget.self)
        return contains(window) {
            gtk_swift_is_label($0) != 0 && gtk_label_get_text(OpaquePointer($0)).map { String(cString: $0) } == "shown"
        } == nil ? nil : window
    }
}

private func selectTab(_ window: Widget, _ index: Int) {
    guard let stack = contains(window, { String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkStack" }),
          var page = gtk_widget_get_first_child(stack) else { return XCTFail("no tabs") }
    for _ in 0..<index { page = gtk_widget_get_next_sibling(page) }
    gtk_stack_set_visible_child(OpaquePointer(stack), page)
}
