import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #230: a presentation survives parent rebuilds: the same window (or
/// popover) stays open, once, and isPresented stays true, inside and
/// outside a lazy row; setting isPresented to false after the rebuilds
/// still closes it. Mirrors Win32PresentationRebuildTests (#231). Real
/// mapped window.
final class GTK4PresentationRebuildTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testSheetSurvivesParentRebuilds() throws { try assertOnePresentation(.sheet, inLazyRow: false) }
    func testSheetInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.sheet, inLazyRow: true) }
    func testItemSheetSurvivesParentRebuilds() throws { try assertOnePresentation(.itemSheet, inLazyRow: false) }
    func testItemSheetInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.itemSheet, inLazyRow: true) }
    func testPopoverSurvivesParentRebuilds() throws { try assertOnePresentation(.popover, inLazyRow: false) }
    func testPopoverInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.popover, inLazyRow: true) }
    func testFullScreenCoverSurvivesParentRebuilds() throws { try assertOnePresentation(.fullScreenCover, inLazyRow: false) }
    func testFullScreenCoverInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.fullScreenCover, inLazyRow: true) }
    func testAlertSurvivesParentRebuilds() throws { try assertOnePresentation(.alert, inLazyRow: false) }
    func testAlertInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.alert, inLazyRow: true) }
    func testConfirmationDialogSurvivesParentRebuilds() throws { try assertOnePresentation(.confirmationDialog, inLazyRow: false) }
    func testConfirmationDialogInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.confirmationDialog, inLazyRow: true) }

    func testSheetDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.sheet, inLazyRow: false) }
    func testSheetInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.sheet, inLazyRow: true) }
    func testItemSheetDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.itemSheet, inLazyRow: false) }
    func testItemSheetInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.itemSheet, inLazyRow: true) }
    func testPopoverDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.popover, inLazyRow: false) }
    func testPopoverInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.popover, inLazyRow: true) }
    func testFullScreenCoverDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.fullScreenCover, inLazyRow: false) }
    func testFullScreenCoverInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.fullScreenCover, inLazyRow: true) }
    func testAlertDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.alert, inLazyRow: false) }
    func testAlertInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.alert, inLazyRow: true) }
    func testConfirmationDialogDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.confirmationDialog, inLazyRow: false) }
    func testConfirmationDialogInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.confirmationDialog, inLazyRow: true) }

    /// Closed by the user (the window closed), then shown again: a new
    /// presentation opens.
    func testSheetReopensAfterUserClose() throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe, presentation: .sheet, inLazyRow: true))
        defer { close(window) }
        let first = try XCTUnwrap(presentations(in: root).first, "not presented")
        probe.parent.wrappedValue = 1
        spin()
        gtk_window_close(windowPointer(first))
        spin()
        XCTAssertFalse(probe.shown.wrappedValue, "isPresented not reset by the close")
        XCTAssertEqual(presentations(in: root).count, 0)
        probe.shown.wrappedValue = true
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "not shown again")
        probe.shown.wrappedValue = false
        spin()
    }

    /// Closed by the user (popped down), then shown again: a new popover
    /// opens, after parent rebuilds.
    func testPopoverReopensAfterUserClose() throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe, presentation: .popover, inLazyRow: true))
        defer { close(window) }
        let first = try XCTUnwrap(presentations(in: root).first, "not presented")
        probe.parent.wrappedValue = 1
        spin()
        gtk_swift_popover_popdown(first)
        spin()
        XCTAssertFalse(probe.shown.wrappedValue, "isPresented not reset by the close")
        XCTAssertEqual(presentations(in: root).count, 0)
        probe.shown.wrappedValue = true
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "not shown again")
        probe.parent.wrappedValue = 2
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "not kept across the rebuild")
        probe.shown.wrappedValue = false
        spin()
        XCTAssertEqual(presentations(in: root).count, 0, "not dismissed")
    }

    // #236: an open popover whose presenting view is removed (with its
    // widget) is freed, with its kept state.
    func testPopoverFreedWhenPresenterRemoved() throws { try assertPopoverFreed(.plain) }
    func testPopoverInLazyRowFreedWhenPresenterRemoved() throws { try assertPopoverFreed(.inLazyRow) }
    func testPopoverFreedWhenLazyRowRemoved() throws { try assertPopoverFreed(.lazyRowRemoved) }

    private func assertPopoverFreed(_ placement: RemovablePresenter.Placement, line: UInt = #line) throws {
        let probe = RemovalProbe()
        let (window, root) = try presented(RemovablePresenter(probe: probe, placement: placement))
        defer { close(window) }
        let popover = try XCTUnwrap(presentations(in: root).first, "\(placement): not presented", line: line)
        let anchor = try XCTUnwrap(widget(in: root, showing: "anchor"), line: line)
        let stateObject = try XCTUnwrap(g_object_get_data(UnsafeMutableRawPointer(anchor).assumingMemoryBound(to: GObject.self),
                                                          gtkPresentationStateKey),
                                        "\(placement): no kept presentation state", line: line)
        let popoverFreed = FinalizeFlag(UnsafeMutableRawPointer(popover))
        let stateFreed = FinalizeFlag(stateObject)
        // A rebuild that keeps the presenter keeps the popover.
        probe.parent.wrappedValue = 1
        spin()
        XCTAssertFalse(popoverFreed.finalized, "\(placement): freed while its presenter is shown", line: line)
        XCTAssertEqual(presentations(in: root).count, 1, "\(placement): not kept across a rebuild", line: line)
        probe.showRow.wrappedValue = false
        spin()
        XCTAssertFalse(shows(root, "anchor"), "\(placement): presenter not removed", line: line)
        XCTAssertEqual(presentations(in: root).count, 0, "\(placement): still shown", line: line)
        XCTAssertTrue(popoverFreed.finalized, "\(placement): popover not freed", line: line)
        XCTAssertTrue(stateFreed.finalized, "\(placement): presentation state not freed", line: line)
    }

    private func assertOnePresentation(_ presentation: Presentation, inLazyRow: Bool, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe, presentation: presentation, inLazyRow: inLazyRow))
        defer {
            probe.shown.wrappedValue = false
            spin()
            closeAll(root)
            close(window)
        }
        let first = presentations(in: root)
        XCTAssertEqual(first.count, 1, "\(presentation) not presented", line: line)
        probe.parent.wrappedValue = 1
        spin()
        probe.parent.wrappedValue = 2
        spin()
        XCTAssertTrue(shownTexts(in: root).contains("rebuild 2"), "no rebuild", line: line)
        let after = presentations(in: root)
        XCTAssertEqual(after.count, 1, "\(presentation): \(after.count) after 2 parent rebuilds", line: line)
        XCTAssertEqual(after, first, "\(presentation): closed and reopened", line: line)
        XCTAssertTrue(probe.shown.wrappedValue, "\(presentation): isPresented was reset", line: line)
    }

    private func assertDismissAfterRebuilds(_ presentation: Presentation, inLazyRow: Bool, line: UInt = #line) throws {
        let probe = Probe()
        let (window, root) = try presented(Parent(probe: probe, presentation: presentation, inLazyRow: inLazyRow))
        defer {
            closeAll(root)
            close(window)
        }
        probe.parent.wrappedValue = 1
        spin()
        probe.parent.wrappedValue = 2
        spin()
        XCTAssertEqual(presentations(in: root).count, 1, "\(presentation) before dismiss", line: line)
        probe.shown.wrappedValue = false
        spin()
        XCTAssertEqual(presentations(in: root).count, 0, "\(presentation) not dismissed", line: line)
    }
}

// MARK: - Fixtures

private final class Probe {
    var parent: Binding<Int>!
    var shown: Binding<Bool>!
}

private enum Presentation: CustomStringConvertible {
    case sheet, itemSheet, popover, fullScreenCover, alert, confirmationDialog
    var description: String {
        switch self {
        case .sheet: "sheet"
        case .itemSheet: "sheet(item:)"
        case .popover: "popover"
        case .fullScreenCover: "fullScreenCover"
        case .alert: "alert"
        case .confirmationDialog: "confirmationDialog"
        }
    }
}

private struct Item: Identifiable { let id: Int }

private struct Presenter: View {
    let presentation: Presentation
    let shown: Binding<Bool>
    var body: some View {
        let item = Binding<Item?>(get: { shown.wrappedValue ? Item(id: 1) : nil },
                                  set: { shown.wrappedValue = $0 != nil })
        return content(item: item)
    }

    @SwiftOpenUI.ViewBuilder
    private func content(item: Binding<Item?>) -> some View {
        switch presentation {
        case .sheet:
            Text("anchor").sheet(isPresented: shown) { Text("presented") }
        case .itemSheet:
            Text("anchor").sheet(item: item) { _ in Text("presented") }
        case .popover:
            Text("anchor").popover(isPresented: shown) { Text("presented") }
        case .fullScreenCover:
            Text("anchor").fullScreenCover(isPresented: shown) { Text("presented") }
        case .alert:
            Text("anchor").alert("Alert", isPresented: shown, actions: [AlertButton("OK")], message: "presented")
        case .confirmationDialog:
            Text("anchor").confirmationDialog("Dialog", isPresented: shown, titleVisibility: .visible,
                                              actions: [AlertButton("OK")], message: "presented")
        }
    }
}

private struct Parent: View {
    let probe: Probe
    let presentation: Presentation
    let inLazyRow: Bool
    @SwiftOpenUI.State var parent = 0
    @SwiftOpenUI.State var shown = true
    var body: some View {
        probe.parent = $parent
        probe.shown = $shown
        let shownBinding = $shown
        let presentation = presentation
        return VStack {
            if parent > 0 { Text("rebuild \(parent)") }
            if inLazyRow {
                LazyVStack(Array(0..<5)) { i in
                    if i == 0 {
                        Presenter(presentation: presentation, shown: shownBinding)
                    } else {
                        Text("row \(i)")
                    }
                }
            } else {
                Presenter(presentation: presentation, shown: shownBinding)
            }
        }
    }
}

/// A popover presenter the parent can remove: shown directly, inside a
/// lazy row's content, or as a lazy row the parent removes.
private final class RemovalProbe {
    var parent: Binding<Int>!
    var showRow: Binding<Bool>!
}

private struct RemovablePresenter: View {
    enum Placement: CustomStringConvertible {
        case plain, inLazyRow, lazyRowRemoved
        var description: String {
            switch self {
            case .plain: "plain"
            case .inLazyRow: "in a lazy row"
            case .lazyRowRemoved: "lazy row removed"
            }
        }
    }

    let probe: RemovalProbe
    let placement: Placement
    @SwiftOpenUI.State var parent = 0
    @SwiftOpenUI.State var showRow = true
    @SwiftOpenUI.State var shown = true
    var body: some View {
        probe.parent = $parent
        probe.showRow = $showRow
        let shownBinding = $shown
        let showRow = showRow
        return VStack {
            if parent > 0 { Text("rebuild \(parent)") }
            switch placement {
            case .plain:
                if showRow { Presenter(presentation: .popover, shown: shownBinding) }
            case .inLazyRow:
                LazyVStack(Array(0..<5)) { i in
                    if i == 0 {
                        if showRow { Presenter(presentation: .popover, shown: shownBinding) }
                    } else {
                        Text("row \(i)")
                    }
                }
            case .lazyRowRemoved:
                LazyVStack(Array((showRow ? 0 : 1)..<5)) { i in
                    if i == 0 {
                        Presenter(presentation: .popover, shown: shownBinding)
                    } else {
                        Text("row \(i)")
                    }
                }
            }
        }
    }
}

/// Set when a GObject is finalized (a weak ref). Never freed: a leaked
/// object keeps pointing at it.
private final class FinalizeFlag {
    private let flag = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    var finalized: Bool { flag.pointee }

    init(_ object: UnsafeMutableRawPointer) {
        flag.pointee = false
        g_object_weak_ref(object.assumingMemoryBound(to: GObject.self), { data, _ in
            data!.assumingMemoryBound(to: Bool.self).pointee = true
        }, gpointer(flag))
    }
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

private func shows(_ widget: Widget, _ text: String) -> Bool {
    var found = false
    walk(widget) { w in if labelText(w) == text { found = true } }
    return found
}

/// The first label in `root` showing `text`.
private func widget(in root: Widget, showing text: String) -> Widget? {
    var found: Widget?
    walk(root) { w in if found == nil, labelText(w) == text { found = w } }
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

/// The text of every mapped label.
private func shownTexts(in root: Widget) -> [String] {
    var texts: [String] = []
    walk(root) { w in
        if gtk_widget_get_mapped(w) != 0, let text = labelText(w) { texts.append(text) }
    }
    return texts
}
