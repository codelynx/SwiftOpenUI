import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #554: the bar of a NavigationStack in a cover or popover is seen there,
/// above the content, and never becomes the app window's. Real windows.
final class GTK4ContentBarTests: XCTestCase {
    private var window: Widget?

    override func setUpWithError() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0 || gtk_init_check() != 0, "GTK not available")
        saved = []
    }

    override func tearDown() {
        window.map { gtk_window_destroy(windowPointer($0)) }
        window = nil
        settleWindows(atLeast: 0.05)
    }

    func testCover() throws { try check { view, open, model in AnyView(view.fullScreenCover(isPresented: open) { Page(model: model) }) } }
    func testPopover() throws { try check { view, open, model in AnyView(view.popover(isPresented: open) { Page(model: model) }) } }

    private func check(_ present: @escaping (AnyView, Binding<Bool>, Model) -> AnyView, line: UInt = #line) throws {
        let model = Model()
        let window = show(App(model: model, present: present))
        model.isOpen = true
        settle()
        try assertBar(model, ["Page 0", "Save 0"], "text 0", "open")

        // The content, the presenting view, and both.
        model.page = 1
        settle()
        try assertBar(model, ["Page 1", "Save 1"], "text 1", "content rebuilt")
        model.app = 1
        settle()
        try assertBar(model, ["Page 1", "Save 1"], "text 1", "presenting view rebuilt")
        tap("Save 1")
        XCTAssertEqual(saved, [1])

        tap("Next")
        try assertBar(model, ["Pushed"], "pushed text", "pushed")
        let back = try XCTUnwrap(barButtons().first { gtk_widget_get_mapped($0) != 0 }, "no way back")
        activate(back)
        try assertBar(model, ["Page 1", "Save 1"], "text 1", "back")

        // Without a stack there is no bar, and with one again there is.
        model.hasStack = false
        settle()
        XCTAssertEqual(contentBars(), [], "no stack")
        XCTAssertTrue(shown("text 1") != nil)
        model.hasStack = true
        settle()
        try assertBar(model, ["Page 1", "Save 1"], "text 1", "a stack again")

        model.isOpen = false
        settle()
        XCTAssertEqual(contentBars(), [])
        XCTAssertEqual(texts(in: try XCTUnwrap(gtk_window_get_titlebar(windowPointer(window)))), ["App 1"])
    }

    /// The bar is on screen above the content, whole, and the app window has
    /// its own.
    private func assertBar(_ model: Model, _ expected: [String], _ text: String, _ when: String) throws {
        let bars = contentBars()
        XCTAssertEqual(bars.count, 1, when)
        let bar = try XCTUnwrap(bars.first, when)
        XCTAssertTrue(Set(texts(in: bar)).isSuperset(of: expected), "\(when): \(texts(in: bar))")
        XCTAssertGreaterThan(gtk_widget_get_height(bar), 20, when)
        let label = try XCTUnwrap(shown(text), "\(when): \(text)")
        let root = try XCTUnwrap(gtk_widget_get_parent(bar))
        var above = graphene_rect_t(), below = graphene_rect_t()
        XCTAssertTrue(gtk_widget_compute_bounds(bar, root, &above) != 0 && gtk_widget_compute_bounds(label, root, &below) != 0)
        XCTAssertGreaterThanOrEqual(below.origin.y, above.origin.y + above.size.height, when)
        XCTAssertLessThanOrEqual(Int32(below.origin.y + below.size.height), gtk_widget_get_height(root), when)
        let own = try XCTUnwrap(gtk_window_get_titlebar(windowPointer(window!)), when)
        XCTAssertEqual(texts(in: own), ["App \(model.app)"], when)
    }

    // MARK: - Helpers

    private typealias Widget = UnsafeMutablePointer<GtkWidget>

    private func settle() { settleWindows(atLeast: 0.4) }

    private func show(_ view: some View) -> Widget {
        let window = gtk_window_new()!
        self.window = window
        let content = widgetFromOpaque(gtkRenderView(view))
        gtk_window_set_default_size(windowPointer(window), 500, 400)
        gtk_window_set_child(windowPointer(window), content)
        if let bar = findTitlebar(in: content) { gtk_window_set_titlebar(windowPointer(window), bar) }
        gtk_window_present(windowPointer(window))
        settle()
        return window
    }

    private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
        visit(widget)
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            walk(current, visit)
            child = gtk_widget_get_next_sibling(current)
        }
    }

    private func onScreen(_ type: String) -> [Widget] {
        var found: [Widget] = []
        let toplevels = gtk_window_get_toplevels()
        for i in 0..<g_list_model_get_n_items(toplevels) {
            guard let item = g_list_model_get_item(toplevels, i) else { continue }
            g_object_unref(item)
            walk(item.assumingMemoryBound(to: GtkWidget.self)) {
                if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == type, gtk_widget_get_mapped($0) != 0 { found.append($0) }
            }
        }
        return found
    }

    private func contentBars() -> [Widget] {
        onScreen("GtkHeaderBar").filter { $0 != gtk_window_get_titlebar(windowPointer(window!)) }
    }

    private func barButtons() -> [Widget] {
        var found: [Widget] = []
        contentBars().first.map { walk($0) { if gtk_swift_get_widget_type($0) == gtk_button_get_type() { found.append($0) } } }
        return found
    }

    private func text(_ label: Widget) -> String { String(cString: gtk_label_get_text(OpaquePointer(label))) }

    private func texts(in widget: Widget) -> [String] {
        onScreen("GtkLabel").filter { gtk_widget_is_ancestor($0, widget) != 0 }.map(text)
    }

    private func shown(_ name: String) -> Widget? { onScreen("GtkLabel").first { text($0) == name } }

    private func tap(_ title: String) {
        guard let label = shown(title), let button = gtk_widget_get_ancestor(label, gtk_button_get_type()) else {
            return XCTFail("no button \(title)")
        }
        activate(button)
    }

    private func activate(_ button: Widget) {
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
        settle()
    }
}

private final class Model: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var isOpen = false
    @SwiftOpenUI.Published var app = 0
    @SwiftOpenUI.Published var page = 0
    @SwiftOpenUI.Published var hasStack = true
}

nonisolated(unsafe) private var saved: [Int] = []

private struct App: View {
    @ObservedObject var model: Model
    let present: (AnyView, Binding<Bool>, Model) -> AnyView
    var body: some View {
        NavigationStack {
            present(AnyView(Text("anchor \(model.app)")), Binding(get: { model.isOpen }, set: { model.isOpen = $0 }), model)
                .navigationTitle("App \(model.app)")
        }
    }
}

private struct Page: View {
    @ObservedObject var model: Model
    var body: some View {
        let page = model.page
        if model.hasStack {
            NavigationStack {
                VStack {
                    Text("text \(page)")
                    NavigationLink("Next") { Text("pushed text").navigationTitle("Pushed") }
                }
                .navigationTitle("Page \(page)")
                .toolbar { ToolbarItem(placement: .trailing) { Button("Save \(page)") { saved.append(page) } } }
            }
        } else {
            Text("text \(page)")
        }
    }
}
