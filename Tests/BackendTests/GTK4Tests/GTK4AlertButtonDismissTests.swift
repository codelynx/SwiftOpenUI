import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A button in an alert or confirmation dialog runs its action, closes the
/// dialog and resets `isPresented`, so the dialog can be presented again,
/// as in SwiftUI. (A button destroyed the dialog without resetting it; only
/// closing the window did.) Real mapped window.
final class GTK4AlertButtonDismissTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testAlertButtonResetsIsPresented() throws { try assertButtonDismisses(.alert, button: "OK") }
    func testAlertCancelButtonResetsIsPresented() throws { try assertButtonDismisses(.alert, button: "Cancel") }
    func testConfirmationDialogButtonResetsIsPresented() throws { try assertButtonDismisses(.confirmationDialog, button: "OK") }
    func testConfirmationDialogCancelButtonResetsIsPresented() throws {
        try assertButtonDismisses(.confirmationDialog, button: "Cancel")
    }

    private func assertButtonDismisses(_ kind: DialogKind, button title: String, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Presenter(probe: probe, kind: kind))
        defer {
            closeAll(root)
            close(window)
        }
        let dialog = try XCTUnwrap(presentations(in: root).first, "\(kind) not presented", line: line)
        let button = try XCTUnwrap(button(in: dialog, labelled: title), "no \(title) button", line: line)

        gtk_widget_activate(button)
        spin()

        XCTAssertEqual(probe.tapped, [title], "\(kind): action not run", line: line)
        XCTAssertTrue(presentations(in: root).isEmpty, "\(kind) still open", line: line)
        XCTAssertFalse(probe.shown.wrappedValue, "\(kind): isPresented not reset", line: line)

        probe.shown.wrappedValue = true
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "\(kind) not presented again", line: line)
    }

    // MARK: - Dismissed from code (#459)

    func testAlertDismissedFromCodeCanBePresentedAgain() throws { try dismissFromCode(.alert) }
    func testDialogDismissedFromCodeCanBePresentedAgain() throws { try dismissFromCode(.confirmationDialog) }

    private func dismissFromCode(_ kind: DialogKind) throws {
        let probe = Probe()
        let (window, root) = try presented(Presenter(probe: probe, kind: kind))
        defer { closeAll(root); close(window) }
        for round in 1...2 {
            XCTAssertEqual(presentations(in: root).count, 1, "\(kind) round \(round) not presented")
            probe.shown.wrappedValue = false
            spin()
            XCTAssertEqual(presentations(in: root).count, 0, "\(kind) round \(round) still open")
            probe.shown.wrappedValue = true
            spin()
        }
        // Still dismissed by its own button afterwards.
        let dialog = try XCTUnwrap(presentations(in: root).first)
        gtk_widget_activate(try XCTUnwrap(button(in: dialog, labelled: "OK")))
        spin()
        XCTAssertFalse(probe.shown.wrappedValue)
        XCTAssertTrue(presentations(in: root).isEmpty)
        XCTAssertEqual(probe.tapped, ["OK"])
    }

    /// The window is made in an idle callback after the pass that presents
    /// it. A dismissal before that cancels it.
    func testAlertDismissedBeforeItsWindowExists() throws { try dismissEarly(.alert) }
    func testDialogDismissedBeforeItsWindowExists() throws { try dismissEarly(.confirmationDialog) }
    func testSheetDismissedBeforeItsWindowExists() throws { try dismissEarly(.sheet) }
    func testItemSheetDismissedBeforeItsWindowExists() throws { try dismissEarly(.itemSheet) }
    /// A cover's window is made in the pass itself.
    func testCoverDismissedBeforeItIsShown() throws { try dismissEarly(.cover) }

    private func dismissEarly(_ kind: DialogKind) throws {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let probe = Probe()
        // Rendered presenting, then dismissed by a rebuild before any idle runs.
        let root = widgetFromOpaque(gtkRenderView(Presenter(probe: probe, kind: kind)))
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), root)
        gtk_window_present(windowPointer(window))
        defer { closeAll(root); close(window) }
        let host = try XCTUnwrap(GTKViewHost.owner(ofContainer: root))
        probe.shown.wrappedValue = false
        host.rebuild()
        spin()
        XCTAssertEqual(presentations(in: root).count, 0, "\(kind) presented after its dismissal")
        // A sheet that never appeared isn't reported as dismissed.
        if kind != .cover { XCTAssertEqual(probe.dismissals, 0, "\(kind): onDismiss") }
        // Dismissed and presented again before the first window exists: once.
        for shown in [true, false, true] {
            probe.shown.wrappedValue = shown
            host.rebuild()
        }
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "\(kind)")
        // Still dismissed from code afterwards.
        probe.shown.wrappedValue = false
        spin()
        XCTAssertEqual(presentations(in: root).count, 0, "\(kind) still open")
    }

    /// The item changes before the first item's window exists: only the
    /// new item's sheet is presented.
    func testItemChangedBeforeItsSheetExists() throws {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let probe = Probe()
        let root = widgetFromOpaque(gtkRenderView(ItemPresenter(probe: probe)))
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), root)
        gtk_window_present(windowPointer(window))
        defer { closeAll(root); close(window) }
        let host = try XCTUnwrap(GTKViewHost.owner(ofContainer: root))
        probe.item.wrappedValue = SheetItem(id: 2)
        host.rebuild()
        spin()
        XCTAssertEqual(presentations(in: root).count, 1)
        XCTAssertNil(toplevel("item 1"))
        XCTAssertNotNil(toplevel("item 2"))
        XCTAssertEqual(probe.dismissals, 0)
        // Changed while open: the open sheet shows it (GTK4ItemSheetTests).
        probe.item.wrappedValue = SheetItem(id: 3)
        spin()
        XCTAssertEqual(presentations(in: root).count, 1)
        XCTAssertNotNil(toplevel("item 3"))
        XCTAssertEqual(probe.dismissals, 0)
        probe.item.wrappedValue = nil
        spin()
        XCTAssertEqual(presentations(in: root).count, 0)
        XCTAssertEqual(probe.dismissals, 1)
    }

    // MARK: - dismiss() in a sheet

    func testDismissActionDismissesTheSheet() throws { try dismissAction(item: false) }
    func testDismissActionDismissesTheItemSheet() throws { try dismissAction(item: true) }

    /// `dismiss()` resets the binding and calls `onDismiss`, once, and the
    /// sheet can be presented again.
    private func dismissAction(item: Bool) throws {
        let probe = Probe()
        let (window, root) = try presented(DismissPresenter(probe: probe, item: item))
        defer { closeAll(root); close(window) }
        for round in 1...2 {
            let sheet = try XCTUnwrap(toplevel("presented"), "round \(round) not presented")
            gtk_widget_activate(try XCTUnwrap(button(in: sheet, labelled: "Close")))
            spin()
            XCTAssertEqual(presentations(in: root).count, 0, "round \(round) still open")
            XCTAssertFalse(probe.shown.wrappedValue, "round \(round): binding not reset")
            XCTAssertEqual(probe.dismissals, round, "onDismiss")
            probe.shown.wrappedValue = true
            spin()
        }
        XCTAssertEqual(presentations(in: root).count, 1)
    }

    /// Called while the sheet's content is rendered, before its window shows.
    func testDismissActionWhileTheSheetIsRendered() throws {
        let probe = Probe()
        probe.dismissInBody = true
        let (window, root) = try presented(DismissPresenter(probe: probe, item: false))
        defer { closeAll(root); close(window) }
        XCTAssertEqual(presentations(in: root).count, 0)
        XCTAssertFalse(probe.shown.wrappedValue)
        XCTAssertEqual(probe.dismissals, 1)
        probe.dismissInBody = false
        probe.shown.wrappedValue = true
        spin()
        XCTAssertEqual(presentations(in: root).count, 1)
    }

    /// A `dismiss` kept by the app after its sheet went does nothing, also
    /// to the sheet presented since.
    func testDismissActionAfterItsSheetIsGone() throws { try lateDismissAction(confirming: false) }
    func testConfirmingDismissActionAfterItsSheetIsGone() throws { try lateDismissAction(confirming: true) }

    private func lateDismissAction(confirming: Bool) throws {
        let probe = Probe()
        let (window, root) = try presented(DismissPresenter(probe: probe, item: false, confirming: confirming))
        defer { closeAll(root); close(window) }
        let old = try XCTUnwrap(probe.dismiss)
        probe.shown.wrappedValue = false
        spin()
        XCTAssertEqual(probe.dismissals, 1)
        old()
        spin()
        XCTAssertNil(toplevel("really?"))
        XCTAssertFalse(probe.confirmShown)
        XCTAssertEqual(probe.dismissals, 1)
        probe.shown.wrappedValue = true
        spin()
        old()
        spin()
        XCTAssertNil(toplevel("really?"))
        XCTAssertEqual(presentations(in: root).count, 1, "the new sheet was closed")
        XCTAssertTrue(probe.shown.wrappedValue)
        XCTAssertEqual(probe.dismissals, 1)
    }

    // MARK: - A sheet's dismissal confirmation (#460)

    func testConfirmingDismissalClosesTheSheet() throws { try confirmDismissal(item: false) }
    func testConfirmingDismissalClosesTheItemSheet() throws { try confirmDismissal(item: true) }

    private func confirmDismissal(item: Bool) throws {
        let probe = Probe()
        let (window, root) = try presented(SheetPresenter(probe: probe, item: item))
        defer {
            for w in [toplevel("sheet body"), toplevel("really?")] { w.map { gtk_window_destroy(windowPointer($0)) } }
            close(window)
        }
        for round in 1...2 {
            // Cancel keeps the sheet, and closing it asks again.
            for answer in ["Keep", "Discard"] {
                let sheet = try XCTUnwrap(toplevel("sheet body"), "no sheet, round \(round) \(answer)")
                gtk_window_close(windowPointer(sheet))
                spin()
                XCTAssertTrue(probe.confirmShown)
                let confirmation = try XCTUnwrap(toplevel("really?"), "no confirmation, round \(round) \(answer)")
                gtk_widget_activate(try XCTUnwrap(button(in: confirmation, labelled: answer)))
                spin()
                XCTAssertNil(toplevel("really?"))
                XCTAssertFalse(probe.confirmShown)
                XCTAssertEqual(toplevel("sheet body") == nil, answer == "Discard", "sheet after \(answer), round \(round)")
                XCTAssertEqual(probe.shown.wrappedValue, answer == "Keep")
            }
            XCTAssertEqual(probe.dismissals, round, "onDismiss")
            probe.shown.wrappedValue = true
            spin()
        }
        XCTAssertEqual(probe.tapped, ["Keep", "Discard", "Keep", "Discard"])
        XCTAssertNotNil(toplevel("sheet body"), "not presented again")
    }

    /// The sheet is dismissed from code while its confirmation is open:
    /// confirming then has no sheet left to close.
    func testConfirmingAfterTheSheetIsGone() throws {
        let probe = Probe()
        let (window, _) = try presented(SheetPresenter(probe: probe, item: false))
        defer { close(window) }
        gtk_window_close(windowPointer(try XCTUnwrap(toplevel("sheet body"))))
        spin()
        probe.shown.wrappedValue = false
        spin()
        XCTAssertNil(toplevel("sheet body"))
        if let confirmation = toplevel("really?") {
            gtk_widget_activate(try XCTUnwrap(button(in: confirmation, labelled: "Discard")))
            spin()
        }
        XCTAssertNil(toplevel("really?"))
        XCTAssertFalse(probe.shown.wrappedValue)
        XCTAssertEqual(probe.dismissals, 1)
    }
}

// MARK: - Fixtures

private enum DialogKind: CustomStringConvertible {
    case alert, confirmationDialog, sheet, itemSheet, cover
    var description: String {
        switch self {
        case .alert: return "alert"
        case .confirmationDialog: return "confirmationDialog"
        case .sheet: return "sheet"
        case .itemSheet: return "sheet(item:)"
        case .cover: return "fullScreenCover"
        }
    }
}

private final class Probe {
    var shown: Binding<Bool>!
    var item: Binding<SheetItem?>!
    var tapped: [String] = []
    var confirmShown = false
    var dismissals = 0
    /// The first `dismiss` a sheet was rendered with.
    var dismiss: DismissAction?
    var dismissInBody = false
}

private struct Presenter: View {
    let probe: Probe
    let kind: DialogKind
    @SwiftOpenUI.State var shown = true
    var body: some View {
        probe.shown = $shown
        let probe = probe
        let buttons = [
            AlertButton("OK") { probe.tapped.append("OK") },
            AlertButton("Cancel", role: .cancel) { probe.tapped.append("Cancel") },
        ]
        return content(buttons: buttons)
    }

    @SwiftOpenUI.ViewBuilder
    private func content(buttons: [AlertButton]) -> some View {
        switch kind {
        case .alert:
            Text("anchor").alert("Alert", isPresented: $shown, actions: buttons, message: "presented")
        case .confirmationDialog:
            Text("anchor").confirmationDialog("Dialog", isPresented: $shown, titleVisibility: .visible,
                                              actions: buttons, message: "presented")
        case .sheet:
            Text("anchor").sheet(isPresented: $shown, onDismiss: { probe.dismissals += 1 }) { Text("presented") }
        case .itemSheet:
            Text("anchor").sheet(
                item: Binding(get: { shown ? SheetItem() : nil }, set: { shown = $0 != nil }),
                onDismiss: { probe.dismissals += 1 }) { _ in Text("presented") }
        case .cover:
            Text("anchor").fullScreenCover(isPresented: $shown, onDismiss: { probe.dismissals += 1 }) { Text("presented") }
        }
    }
}

private struct SheetItem: Identifiable { var id = 1 }

private struct ItemPresenter: View {
    let probe: Probe
    @SwiftOpenUI.State var item: SheetItem? = SheetItem()
    var body: some View {
        probe.item = $item
        let probe = probe
        return Text("anchor").sheet(item: $item, onDismiss: { probe.dismissals += 1 }) { item in
            VStack {
                Text("presented")
                Text("item \(item.id)")
            }
        }
    }
}

private struct DismissPresenter: View {
    let probe: Probe
    let item: Bool
    var confirming = false
    @SwiftOpenUI.State var shown = true
    var body: some View {
        probe.shown = $shown
        return content
    }

    @SwiftOpenUI.ViewBuilder
    private var content: some View {
        let probe = probe
        if item {
            Text("anchor").sheet(
                item: Binding(get: { shown ? SheetItem() : nil }, set: { shown = $0 != nil }),
                onDismiss: { probe.dismissals += 1 }) { _ in DismissBody(probe: probe) }
        } else if confirming {
            Text("anchor").sheet(isPresented: $shown, onDismiss: { probe.dismissals += 1 }) {
                DismissBody(probe: probe).dismissalConfirmationDialog(
                    "really?",
                    shouldPresent: Binding(get: { probe.confirmShown }, set: { probe.confirmShown = $0 }),
                    actions: [AlertButton("Discard", role: .destructive) {}])
            }
        } else {
            Text("anchor").sheet(isPresented: $shown, onDismiss: { probe.dismissals += 1 }) { DismissBody(probe: probe) }
        }
    }
}

private struct DismissBody: View {
    let probe: Probe
    @Environment(\.dismiss) var dismiss
    var body: some View {
        let dismiss = dismiss
        if probe.dismiss == nil { probe.dismiss = dismiss }
        if probe.dismissInBody { dismiss() }
        return VStack {
            Text("presented")
            Button("Close") { dismiss() }
        }
    }
}

private struct SheetPresenter: View {
    let probe: Probe
    let item: Bool
    @SwiftOpenUI.State var shown = true
    var body: some View {
        probe.shown = $shown
        return content(shown: $shown)
    }

    @SwiftOpenUI.ViewBuilder
    private func content(shown: Binding<Bool>) -> some View {
        if item {
            Text("anchor").sheet(
                item: Binding(get: { shown.wrappedValue ? SheetItem() : nil }, set: { shown.wrappedValue = $0 != nil }),
                onDismiss: { probe.dismissals += 1 }) { _ in sheetBody }
        } else {
            Text("anchor").sheet(isPresented: shown, onDismiss: { probe.dismissals += 1 }) { sheetBody }
        }
    }

    private var sheetBody: some View {
        let probe = probe
        return Text("sheet body").dismissalConfirmationDialog(
            "really?",
            shouldPresent: Binding(get: { probe.confirmShown }, set: { probe.confirmShown = $0 }),
            actions: [AlertButton("Discard", role: .destructive) { probe.tapped.append("Discard") },
                      AlertButton("Keep", role: .cancel) { probe.tapped.append("Keep") }])
    }
}

// MARK: - Helpers

/// The visible window showing `text`.
private func toplevel(_ text: String) -> Widget? {
    let list = gtk_window_get_toplevels()
    var found: Widget?
    for i in 0..<g_list_model_get_n_items(list) {
        guard let item = g_list_model_get_item(list, i) else { continue }
        let window = item.assumingMemoryBound(to: GtkWidget.self)
        if found == nil, gtk_widget_get_visible(window) != 0, shows(window, text) { found = window }
        g_object_unref(item)
    }
    return found
}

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

private func shows(_ widget: Widget, _ text: String) -> Bool {
    var found = false
    walk(widget) { w in if labelText(w) == text { found = true } }
    return found
}

/// The open presentations showing "presented": visible toplevel windows
/// (sheet, cover, alert, dialog) and visible popovers in `root`.
private func presentations(in root: Widget) -> [Widget] {
    var found: [Widget] = []
    let toplevels = gtk_window_get_toplevels()
    for i in 0..<g_list_model_get_n_items(toplevels) {
        guard let item = g_list_model_get_item(toplevels, i) else { continue }
        let window = item.assumingMemoryBound(to: GtkWidget.self)
        // Not the test's own window (its popovers are in its tree).
        let ownWindow = gtk_widget_get_root(root).map { UnsafeMutableRawPointer($0) } == UnsafeMutableRawPointer(window)
        if !ownWindow, gtk_widget_get_visible(window) != 0, shows(window, "presented") { found.append(window) }
        g_object_unref(item)
    }
    walk(root) { w in
        if typeName(w) == "GtkPopover", gtk_widget_get_visible(w) != 0, shows(w, "presented") { found.append(w) }
    }
    return found
}

/// Close whatever a failed test left open.
private func closeAll(_ root: Widget) {
    for p in presentations(in: root) where typeName(p) != "GtkPopover" {
        gtk_window_destroy(windowPointer(p))
    }
    spin()
}

/// The button in `dialog` labelled `title`.
private func button(in dialog: Widget, labelled title: String) -> Widget? {
    var found: Widget?
    walk(dialog) { w in
        guard found == nil, typeName(w) == "GtkButton",
              let label = gtk_button_get_label(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkButton.self)),
              String(cString: label) == title else { return }
        found = w
    }
    return found
}
