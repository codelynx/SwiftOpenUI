import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A sheet or full-screen cover whose content is a NavigationStack shows the
/// stack's header bar, with its title and toolbar items, from the moment it
/// opens, as a main window does. Real mapped windows.
final class GTK4PresentedNavigationTitlebarTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    func testSheetShowsItsNavigationStacksHeaderBar() throws {
        var isPresented = true
        let view = Text("anchor").sheet(isPresented: Binding(get: { isPresented }, set: { isPresented = $0 })) {
            EditorPage()
        }
        let (window, root) = try presented(view)
        defer { closePresented(root); close(window) }

        let sheet = try XCTUnwrap(presentedWindows(besides: root).first, "sheet not presented")
        let titlebar = try XCTUnwrap(gtk_window_get_titlebar(windowPointer(sheet)), "the sheet has no header bar")
        XCTAssertTrue(shows(titlebar, "New Reminder"), "the navigation title is in the header bar")
        XCTAssertEqual(Set(buttonLabels(in: titlebar)).intersection(["Cancel", "Save"]), ["Cancel", "Save"],
                       "the toolbar items are in the header bar")
    }

    func testFullScreenCoverShowsItsNavigationStacksHeaderBar() throws {
        var isPresented = true
        let view = Text("anchor").fullScreenCover(isPresented: Binding(get: { isPresented }, set: { isPresented = $0 })) {
            EditorPage()
        }
        let (window, root) = try presented(view)
        defer { closePresented(root); close(window) }

        let cover = try XCTUnwrap(presentedWindows(besides: root).first, "cover not presented")
        // A full-screen window's title bar has no height: it's in the content.
        XCTAssertNil(gtk_window_get_titlebar(windowPointer(cover)))
        var bar: Widget?
        // On Wayland GTK's own title bar is there too, hidden.
        walk(cover) {
            if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkHeaderBar", gtk_widget_get_mapped($0) != 0 { bar = $0 }
        }
        let titlebar = try XCTUnwrap(bar, "the cover has no header bar")
        XCTAssertGreaterThan(gtk_widget_get_height(titlebar), 20)
        XCTAssertEqual(Set(buttonLabels(in: titlebar)).intersection(["Cancel", "Save"]), ["Cancel", "Save"])
    }
}

// MARK: - Fixtures

private struct EditorPage: View {
    var body: some View {
        NavigationStack {
            Text("presented")
                .navigationTitle("New Reminder")
                .toolbar {
                    ToolbarItem(placement: .leading) { Button("Cancel") {} }
                    ToolbarItem(placement: .trailing) { Button("Save") {} }
                }
        }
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

private func shows(_ widget: Widget, _ text: String) -> Bool {
    var found = false
    walk(widget) { w in
        if gtk_swift_is_label(w) != 0, let t = gtk_label_get_text(OpaquePointer(w)), String(cString: t) == text {
            found = true
        }
    }
    return found
}

private func buttonLabels(in widget: Widget) -> [String] {
    var labels: [String] = []
    walk(widget) { w in
        guard String(cString: g_type_name(gtk_swift_get_widget_type(w))) == "GtkButton",
              let label = gtk_button_get_label(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkButton.self))
        else { return }
        labels.append(String(cString: label))
    }
    return labels
}

/// Visible toplevel windows other than the test's own that show "presented".
private func presentedWindows(besides root: Widget) -> [Widget] {
    var found: [Widget] = []
    let toplevels = gtk_window_get_toplevels()
    for i in 0..<g_list_model_get_n_items(toplevels) {
        guard let item = g_list_model_get_item(toplevels, i) else { continue }
        let window = item.assumingMemoryBound(to: GtkWidget.self)
        let ownWindow = gtk_widget_get_root(root).map { UnsafeMutableRawPointer($0) } == UnsafeMutableRawPointer(window)
        if !ownWindow, gtk_widget_get_visible(window) != 0, shows(window, "presented") { found.append(window) }
        g_object_unref(item)
    }
    return found
}

private func closePresented(_ root: Widget) {
    for window in presentedWindows(besides: root) {
        gtk_window_destroy(windowPointer(window))
    }
    spin()
}
