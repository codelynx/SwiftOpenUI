import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A text that is built after the modifiers around it gets their settings
/// too (#686). Its label must be like the one of a text built with them.
final class GTK4LaterTextSettingsTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private typealias Setting = (AnyView) -> AnyView
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.01)
    }

    fileprivate static let long = "The quick Brown fox jumps over the lazy dog, then turns around and jumps back over it again"

    private static let settings: [(name: String, set: Setting)] = [
        ("one line", { AnyView($0.lineLimit(1)) }),
        ("two lines", { AnyView($0.lineLimit(2)) }),
        ("truncation", { AnyView($0.truncationMode(.head)) }),
        ("truncated line", { AnyView($0.lineLimit(1).truncationMode(.middle)) }),
        ("spacing", { AnyView($0.lineSpacing(9)) }),
        ("alignment", { AnyView($0.multilineTextAlignment(.trailing)) }),
        ("upper case", { AnyView($0.textCase(.uppercase)) }),
        ("underline", { AnyView($0.underline()) }),
        ("strikethrough", { AnyView($0.strikethrough()) }),
        ("selection", { AnyView($0.textSelection(.enabled)) }),
        ("two of a kind", { AnyView($0.lineLimit(3).lineLimit(1).textCase(.lowercase).textCase(.uppercase)) }),
        // By CSS, which reaches them anyway.
        ("font", { AnyView($0.font(.title)) }),
        ("headline", { AnyView($0.font(.headline)) }),
        ("weight", { AnyView($0.fontWeight(.black)) }),
        ("italic", { AnyView($0.italic()) }),
    ]

    /// `later` changes the view that `show` has shown, so that its text is
    /// built anew. Then it is like before the change, and unlike one without
    /// the setting.
    private func check(_ place: String, text: String = long, line: UInt = #line, _ view: @escaping () -> some View,
                       later: () throws -> Void) throws {
        for (name, set) in Self.settings {
            defer { tearDown() }
            model.n = 0
            show(view())
            try later()
            let plain = try label(text)
            tearDown()
            model.n = 0
            show(set(AnyView(view())))
            try later()
            let found = try label(text)
            tearDown()
            show(set(AnyView(VStack { Text(text) })))
            let expected = try label(text)
            XCTAssertNotEqual(expected, plain, "\(name), \(place): no difference to see", line: line)
            XCTAssertEqual(found, expected, "\(name), \(place)", line: line)
        }
    }

    private func change() { model.n = 1; settleWindows(atLeast: 0.05) }

    func testAViewThatRebuildsItself() throws {
        try check("rebuilt", { VStack { Child(model: model, rebuilds: true) } }, later: change)
        try check("updated in place", { VStack { Child(model: model, rebuilds: false) } }, later: change)
        try check("in a child", { VStack { Around { Child(model: model, rebuilds: true) } } }, later: change)
    }

    func testRowsOfALazyList() throws {
        let rows = Array(0..<400)
        func scroll() throws {
            settleWindows(atLeast: 0.1)
            let list = try XCTUnwrap(descendant { typeName($0) == "GtkScrolledWindow" })
            let adjustment = gtk_scrolled_window_get_vadjustment(OpaquePointer(list))
            gtk_adjustment_set_value(adjustment, gtk_adjustment_get_upper(adjustment) * 0.9)
            settleWindows(atLeast: 0.1)
        }
        // The others have another text.
        func row(_ n: Int) -> some View { Text(n < 300 ? "above" : Self.long) }
        try check("LazyVStack", { ScrollView { LazyVStack { ForEach(rows, id: \.self, content: row) } } }, later: scroll)
        try check("List", { List { ForEach(rows, id: \.self, content: row) } }, later: scroll)
    }

    func testAGeometryReaderOfAnotherSize() throws {
        try check("GeometryReader", { GeometryReader { size in Text(size.size.width > 350 ? Self.long : "narrow") } }, later: {
            gtk_window_set_default_size(try XCTUnwrap(windows.last), 400, 400)
            settleWindows(atLeast: 0.3)
        })
    }

    func testAPage() throws {
        try check("page", { NavigationStack { NavigationLink("open") { Text(Self.long) } } }, later: {
            try click("open")
            settleWindows(atLeast: 0.4)
        })
        try check("page that rebuilds itself", { NavigationStack { NavigationLink("open") { VStack { Child(model: model, rebuilds: true) } } } }, later: {
            try click("open")
            settleWindows(atLeast: 0.4)
            change()
        })
    }

    func testOtherContainers() throws {
        try check("DisclosureGroup", { VStack { Following(model: model) { DisclosureGroup("group", isExpanded: shown) { Text(Self.long) } } } }, later: change)
        try check("if", { VStack { Shown(model: model) } }, later: change)
        try check("TabView", { TabView { Tab("a") { Text("a page") }; Tab("b") { Text(Self.long) } } }, later: {
            let stack = try XCTUnwrap(descendant { typeName($0) == "GtkStack" })
            let page = try XCTUnwrap(gtk_widget_get_last_child(stack))
            gtk_stack_set_visible_child(OpaquePointer(stack), page)
            settleWindows(atLeast: 0.3)
        })
    }

    /// An inner setting wins over one around a view that is built later.
    func testTheInnerSettingWins() throws {
        typealias Pair = (name: String, inner: Setting, outer: Setting)
        let pairs: [Pair] = [
            ("lines", { AnyView($0.lineLimit(2)) }, { AnyView($0.lineLimit(1)) }),
            ("no limit", { AnyView($0.lineLimit(nil)) }, { AnyView($0.lineLimit(1)) }),
            ("truncation", { AnyView($0.truncationMode(.head)) }, { AnyView($0.truncationMode(.middle)) }),
            ("spacing", { AnyView($0.lineSpacing(2)) }, { AnyView($0.lineSpacing(12)) }),
            ("alignment", { AnyView($0.multilineTextAlignment(.trailing)) }, { AnyView($0.multilineTextAlignment(.center)) }),
            ("case", { AnyView($0.textCase(nil)) }, { AnyView($0.textCase(.uppercase)) }),
            ("underline", { AnyView($0.underline(false)) }, { AnyView($0.underline()) }),
            ("strikethrough", { AnyView($0.strikethrough(false)) }, { AnyView($0.strikethrough()) }),
            ("selection", { AnyView($0.textSelection(.disabled)) }, { AnyView($0.textSelection(.enabled)) }),
        ]
        for (name, inner, outer) in pairs {
            for rebuilds in [true, false] {
                model.n = 0
                show(outer(AnyView(VStack { Child(model: model, rebuilds: rebuilds, set: inner) })))
                change()
                let found = try label(Self.long)
                tearDown()
                show(VStack { inner(AnyView(Text(Self.long))) })
                XCTAssertEqual(found, try label(Self.long), "\(name), \(rebuilds)")
                tearDown()
            }
        }
    }

    /// The title of a button keeps its one line.
    func testAButtonsTitle() throws {
        for limit in [3, 1] {
            var labels: [String] = []
            for n in [1, 0] {
                model.n = n
                show(VStack { Button {} label: { Child(model: model, rebuilds: true) } }.lineLimit(limit))
                change()
                labels.append(try label(Self.long))
                tearDown()
            }
            XCTAssertEqual(labels[1], labels[0], "\(limit)")
        }
    }

    /// A symbol has the size of the font around it.
    func testASymbol() throws {
        func size() throws -> [gint] {
            let symbol = try XCTUnwrap(descendant { typeName($0) == "GtkLabel" && gtk_swift_label_get_use_markup($0) != 0 })
            return [gtk_widget_get_width(symbol), gtk_widget_get_height(symbol)]
        }
        show(VStack { Image(systemName: "star") }.font(.largeTitle))
        let expected = try size()
        tearDown()
        model.n = 0
        show(VStack { Shown(model: model, view: AnyView(Image(systemName: "star"))) }.font(.largeTitle))
        change()
        XCTAssertEqual(try size(), expected)
    }

    /// A sheet gets them too (#694).
    func testASheet() throws {
        model.n = 0
        show(VStack { Following(model: model) { Text("page").sheet(isPresented: shown) { Child(model: model, rebuilds: true) } } }.lineLimit(1).textCase(.uppercase))
        change()
        settleWindows(atLeast: 0.4)
        let found = try label(Self.long, anywhere: true)
        tearDown()
        show(VStack { Text(Self.long) }.lineLimit(1).textCase(.uppercase))
        XCTAssertEqual(found, try label(Self.long))
    }

    /// So does a popover, but not a menu. Both are children of their button.
    func testAPopover() throws {
        func found(_ view: some View, _ text: String = Self.long) throws -> String {
            model.n = 0
            show(view)
            change()
            settleWindows(atLeast: 0.4)
            defer { tearDown() }
            return try label(text, anywhere: true, mapped: false)
        }
        let opener = VStack { Opener(model: model) }, menu = VStack { Menu("menu") { Text(Self.long) } }
        let expected = try found(VStack { Text(Self.long) }.lineLimit(1).textCase(.uppercase).underline())
        XCTAssertEqual(try found(opener.lineLimit(1).textCase(.uppercase).underline()), expected)
        XCTAssertEqual(try found(menu.lineLimit(1).textCase(.uppercase).underline()), try found(menu))
        // The button itself does.
        XCTAssertTrue(try found(opener.textCase(.uppercase), "open").hasPrefix("OPEN"))
    }

    /// A button's title is updated with the text beside it.
    func testAButtonsCase() throws {
        for after in ["save", "saved"] {
            model.n = 0
            show(VStack { Saves(model: model, after: after) }.textCase(.uppercase))
            XCTAssertTrue(try label("save").hasPrefix("SAVE "))
            change()
            XCTAssertTrue(try label("text 1").hasPrefix("TEXT 1 "))
            XCTAssertTrue(try label(after).hasPrefix(after.uppercased() + " "), after)
            tearDown()
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 300, 400)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(Around { view }))), of: widgetPointer(window))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
    }

    /// All that the settings change of the mapped label with `text`, in any case.
    private func label(_ text: String, anywhere: Bool = false, mapped: Bool = true) throws -> String {
        let found = try XCTUnwrap(descendant(anywhere: anywhere) {
            typeName($0) == "GtkLabel" && (gtk_widget_get_mapped($0) != 0 || !mapped)
                && String(cString: gtk_label_get_text(OpaquePointer($0))).lowercased() == text.lowercased()
        }, "no label")
        let label = OpaquePointer(found)
        let attributes = gtk_label_get_attributes(label).flatMap { pango_attr_list_to_string($0) }
        let font = try XCTUnwrap(pango_font_description_to_string(pango_context_get_font_description(gtk_widget_get_pango_context(found))))
        var height: gint = 0
        // For the line spacing. So wide that a margin doesn't matter.
        gtk_widget_measure(found, GTK_ORIENTATION_VERTICAL, 2000, &height, nil, nil, nil)
        return "\(String(cString: gtk_label_get_text(label)).prefix(12)) wrap \(gtk_label_get_wrap(label)) lines \(gtk_label_get_lines(label)) "
            + "… \(gtk_label_get_ellipsize(label).rawValue) justify \(gtk_label_get_justify(label).rawValue) x \(gtk_label_get_xalign(label)) "
            + "select \(gtk_label_get_selectable(label)) \(attributes.map { String(cString: $0) } ?? "") \(String(cString: font)) height \(height)"
    }

    private func click(_ title: String) throws {
        let label = try XCTUnwrap(descendant { typeName($0) == "GtkLabel" && String(cString: gtk_label_get_text(OpaquePointer($0))).lowercased() == title })
        let button = try XCTUnwrap(gtk_widget_get_ancestor(label, gtk_button_get_type()))
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
    }

    private func typeName(_ widget: Widget) -> String { String(cString: g_type_name(gtk_swift_get_widget_type(widget))) }

    private func descendant(anywhere: Bool = false, where isIt: (Widget) -> Bool) -> Widget? {
        func find(_ widget: Widget) -> Widget? {
            if isIt(widget) { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
        if !anywhere { return windows.last.flatMap { gtk_window_get_child($0) }.flatMap { find($0) } }
        let list = gtk_window_list_toplevels()
        defer { g_list_free(list) }
        var node = list
        while let current = node {
            if let found = find(current.pointee.data.assumingMemoryBound(to: GtkWidget.self)) { return found }
            node = current.pointee.next
        }
        return nil
    }
}

private final class Model: SwiftOpenUI.ObservableObject { @SwiftOpenUI.Published var n = 0 }

nonisolated(unsafe) private let model = Model()
nonisolated(unsafe) private let shown = Binding<Bool>(get: { model.n == 1 }, set: { model.n = $0 ? 1 : 0 })

/// A host, as in an app, which also follows the model.
private struct Around<Content: View>: View {
    @State private var own = 0
    @ViewBuilder let content: () -> Content
    var body: some View { let _ = own; content() }
}

/// Its text changes with the model, and its widgets too if it `rebuilds`.
private struct Child: View {
    @SwiftOpenUI.ObservedObject var model: Model
    let rebuilds: Bool
    var set: (AnyView) -> AnyView = { $0 }
    var body: some View {
        // Not an `if` outside: the view would be part of the one around it.
        VStack {
            set(AnyView(Text(model.n == 0 ? "short" : GTK4LaterTextSettingsTests.long)))
            if rebuilds, model.n == 1 { Color.blue.frame(width: 5, height: 5) }
        }
    }
}

private struct Following<Content: View>: View {
    @SwiftOpenUI.ObservedObject var model: Model
    @ViewBuilder let content: () -> Content
    var body: some View { let _ = model.n; content() }
}

private struct Opener: View {
    @SwiftOpenUI.ObservedObject var model: Model
    var body: some View {
        VStack {
            Button("open") {}.popover(isPresented: shown) { Text(GTK4LaterTextSettingsTests.long) }
            if model.n == 1 { Color.blue.frame(width: 5, height: 5) }
        }
    }
}

private struct Saves: View {
    @SwiftOpenUI.ObservedObject var model: Model
    let after: String
    var body: some View { VStack { Text("Text \(model.n)"); Button(model.n == 0 ? "Save" : after) {} } }
}

private struct Shown: View {
    @SwiftOpenUI.ObservedObject var model: Model
    var view = AnyView(Text(GTK4LaterTextSettingsTests.long))
    var body: some View { VStack { if model.n == 1 { view } } }
}
