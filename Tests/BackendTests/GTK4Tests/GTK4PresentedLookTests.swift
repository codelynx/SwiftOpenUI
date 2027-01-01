import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// The content of a sheet, cover or popover has the color, font and text
/// settings around the view that opens it, as in SwiftUI (#694): it looks as if
/// it were in that place.
final class GTK4PresentedLookTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private typealias Setting = (AnyView) -> AnyView
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
        model.n = 0
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    /// Short enough for a popover on a small screen: GTK shows none that is wider.
    private static let long = "The quick Brown fox jumps over"
    private static let red = Color(red: 1, green: 0, blue: 0), blue = Color(red: 0, green: 0, blue: 1)

    private static let settings: [(name: String, set: Setting)] = [
        ("color", { AnyView($0.foregroundColor(red)) }),
        ("style", { AnyView($0.foregroundStyle(blue)) }),
        ("font", { AnyView($0.font(.largeTitle)) }),
        ("headline", { AnyView($0.font(.headline)) }),
        ("font with a weight", { AnyView($0.font(.system(size: 20, weight: .black))) }),
        ("weight", { AnyView($0.fontWeight(.light)) }),
        ("bold", { AnyView($0.bold()) }),
        ("light title", { AnyView($0.font(.title).fontWeight(.light)) }),
        ("italic", { AnyView($0.italic()) }),
        ("lines", { AnyView($0.lineLimit(2)) }),
        ("upper case", { AnyView($0.textCase(.uppercase)) }),
        ("truncation", { AnyView($0.truncationMode(.head)) }),
        ("alignment", { AnyView($0.multilineTextAlignment(.trailing)) }),
        ("spacing", { AnyView($0.lineSpacing(9)) }),
        ("underline", { AnyView($0.underline()) }),
        ("strikethrough", { AnyView($0.strikethrough()) }),
        ("selection", { AnyView($0.textSelection(.enabled)) }),
        ("all of the issue", { AnyView($0.font(.largeTitle).foregroundStyle(red).lineLimit(2).textCase(.uppercase)
            .truncationMode(.head).multilineTextAlignment(.trailing)) }),
        ("two of each", { AnyView($0.font(.title).foregroundColor(blue).lineLimit(1).font(.caption).foregroundColor(red).lineLimit(3)) }),
    ]

    fileprivate enum Kind: CaseIterable { case sheet, itemSheet, cover, popover }

    /// What `view` looks like in its place.
    private func inPlace(_ view: some View) throws -> String {
        defer { tearDown() }
        show(view)
        return try look()
    }

    func testTheSettingsAround() throws {
        let plain = try inPlace(VStack { Text(Self.long) })
        for (name, set) in Self.settings {
            let expected = try inPlace(set(AnyView(VStack { Text(Self.long) })))
            XCTAssertNotEqual(expected, plain, "\(name): no difference to see")
            for kind in Kind.allCases {
                show(set(AnyView(VStack { Presenter(kind: kind) { Text(Self.long) } })))
                settleWindows(atLeast: 0.2)
                XCTAssertEqual(try look(), expected, "\(name), \(kind)")
                tearDown()
            }
        }
    }

    /// The settings change while it is open; it stays open.
    func testTheyChangeWhileItIsOpen() throws {
        for (name, set) in Self.settings {
            let expected = try inPlace(set(AnyView(VStack { Text(Self.long) })))
            for kind in Kind.allCases {
                model.n = 0
                show(Changing(model: model) { n in
                    let view = AnyView(VStack { Presenter(kind: kind) { Text(Self.long) } })
                    return n == 1 ? set(view) : AnyView(view.font(.body))
                })
                settleWindows(atLeast: 0.2)
                let place = gtk_widget_get_ancestor(try text(), kind == .popover ? gtk_popover_get_type() : gtk_window_get_type())
                XCTAssertNotNil(place, "\(name), \(kind)")
                for (n, look) in [(1, expected), (0, try look()), (1, expected)] {
                    model.n = n
                    settleWindows(atLeast: 0.15)
                    XCTAssertEqual(try self.look(), look, "\(name), \(kind), \(n)")
                }
                tearDown()
            }
        }
    }

    /// The same view with another value in its setting: nothing else changes.
    func testAnotherValueWhileItIsOpen() throws {
        func view(_ n: Int, _ content: some View) -> some View {
            VStack { content }.foregroundColor(n == 0 ? Self.red : Self.blue).lineLimit(n == 0 ? 1 : 3)
                .font(n == 0 ? .title : .caption).textCase(n == 0 ? .uppercase : .lowercase)
        }
        let expected = try [0, 1].map { try inPlace(view($0, Text(Self.long))) }
        for kind in Kind.allCases {
            model.n = 0
            show(Changing(model: model) { AnyView(view($0, Presenter(kind: kind) { Text(Self.long) })) })
            settleWindows(atLeast: 0.2)
            let window = gtk_widget_get_root(try text())
            for n in [0, 1, 0] {
                model.n = n
                settleWindows(atLeast: 0.15)
                XCTAssertEqual(try look(), expected[n], "\(kind), \(n)")
                XCTAssertEqual(gtk_widget_get_root(try text()), window, "\(kind), \(n): opened again")
            }
            tearDown()
        }
    }

    /// What is set in the content wins.
    func testTheInnerSettingWins() throws {
        let inner: Setting = { AnyView($0.foregroundColor(Self.blue).font(.caption).fontWeight(.light).lineLimit(nil).textCase(.lowercase)
            .truncationMode(.middle).multilineTextAlignment(.center).lineSpacing(1).underline(false).strikethrough(false)) }
        let outer: Setting = { AnyView($0.foregroundColor(Self.red).font(.largeTitle).bold().lineLimit(1).textCase(.uppercase)
            .truncationMode(.head).multilineTextAlignment(.trailing).lineSpacing(20).underline().strikethrough()) }
        let expected = try inPlace(inner(AnyView(Text(Self.long))))
        for kind in Kind.allCases {
            for inStack in [false, true] {
                let content = inner(AnyView(Text(Self.long)))
                show(outer(AnyView(VStack { Presenter(kind: kind) { if inStack { VStack { content } } else { content } } })))
                settleWindows(atLeast: 0.2)
                XCTAssertEqual(try look(), expected, "\(kind), \(inStack)")
                tearDown()
            }
        }
    }

    /// Also what is built later in it, and what is opened from in it.
    func testDeeperInside() throws {
        let set: Setting = { AnyView($0.font(.title).italic().foregroundColor(Self.red).lineLimit(1).textCase(.uppercase)) }
        let expected = try inPlace(set(AnyView(VStack { Text(Self.long) })))
        for kind in Kind.allCases {
            show(set(AnyView(VStack { Presenter(kind: kind) { Later(model: model, text: Self.long) } })))
            settleWindows(atLeast: 0.2)
            model.n = 1
            settleWindows(atLeast: 0.2)
            XCTAssertEqual(try look(), expected, "\(kind): built later")
            tearDown()
            model.n = 0
            show(set(AnyView(VStack { Presenter(kind: kind) { VStack { Text("first"); Presenter(kind: .popover) { Text(Self.long) } } } })))
            settleWindows(atLeast: 0.5)
            XCTAssertEqual(try look(), expected, "\(kind): popover in it")
            tearDown()
            show(set(AnyView(VStack { Presenter(kind: kind) { NavigationStack { Text(Self.long) } } })))
            settleWindows(atLeast: 0.3)
            XCTAssertEqual(try look(), expected, "\(kind): page")
            tearDown()
        }
    }

    /// A shape takes the color too, and a symbol the size of the font.
    func testAShapeAndASymbol() throws {
        func sizeOfSymbol() throws -> [gint] {
            let symbol = try XCTUnwrap(descendant { gtk_swift_is_label($0) != 0 && gtk_swift_label_get_use_markup($0) != 0 })
            return [gtk_widget_get_width(symbol), gtk_widget_get_height(symbol)]
        }
        show(VStack { Image(systemName: "star") }.font(.largeTitle))
        let expected = try sizeOfSymbol()
        tearDown()
        for kind in Kind.allCases {
            show(VStack { Presenter(kind: kind) { VStack { Image(systemName: "star"); Seen() } } }.font(.largeTitle).foregroundColor(Self.red))
            settleWindows(atLeast: 0.3)
            XCTAssertEqual(try sizeOfSymbol(), expected, "\(kind)")
            XCTAssertEqual(Seen.color, Self.red, "\(kind)")
            tearDown()
        }
    }

    /// What is about the place isn't taken: the title of a button keeps its one
    /// line whatever is set around it (#638), but not what is opened from it.
    func testFromAButtonsTitle() throws {
        for lines in [3, nil] {
            let expected = try inPlace(VStack { Text(Self.long) }.lineLimit(lines))
            for kind in Kind.allCases {
                show(VStack { Button {} label: { Presenter(kind: kind) { Text(Self.long) } } }.lineLimit(lines))
                settleWindows(atLeast: 0.3)
                XCTAssertEqual(try look(), expected, "\(kind), \(String(describing: lines))")
                tearDown()
            }
        }
    }

    /// The color set in the label of a disabled button, which is faded there.
    func testFromADisabledButtonsLabel() throws {
        let expected = try inPlace(VStack { Text(Self.long) }.foregroundColor(Self.red))
        for kind in Kind.allCases {
            show(VStack { Button {} label: { Presenter(kind: kind) { Text(Self.long) } }.buttonStyle(.plain).disabled(true) }
                .foregroundColor(Self.red))
            settleWindows(atLeast: 0.3)
            XCTAssertEqual(try look(), expected, "\(kind)")
            tearDown()
        }
    }

    /// A toolbar's item doesn't have the color around its stack, nor does what
    /// it opens, shapes included.
    func testFromAToolbar() throws {
        let plain = try inPlace(VStack { Text(Self.long) })
        for kind in Kind.allCases {
            show(NavigationStack {
                Text("page").toolbar { ToolbarItem { Presenter(kind: kind) { VStack { Text(Self.long); Seen() } } } }
            }.foregroundColor(Self.red).font(.title))
            settleWindows(atLeast: 0.4)
            XCTAssertEqual(try look(), plain, "\(kind)")
            XCTAssertNil(Seen.color, "\(kind)")
            tearDown()
        }
    }

    func testFromALazyRow() throws {
        let set: Setting = { AnyView($0.font(.title).foregroundColor(Self.red).lineLimit(1)) }
        let expected = try inPlace(set(AnyView(VStack { Text(Self.long) })))
        for kind in Kind.allCases {
            show(set(AnyView(ScrollView { LazyVStack { ForEach(0..<100) { n in
                if n == 1 { Presenter(kind: kind) { Text(Self.long) } } else { Text("row") }
            } } })))
            settleWindows(atLeast: 0.4)
            XCTAssertEqual(try look(), expected, "\(kind)")
            tearDown()
        }
    }

    /// Content that is only a button with a color of its own keeps it.
    func testAProminentButton() throws {
        func color(_ view: some View) throws -> String {
            defer { tearDown() }
            show(view)
            settleWindows(atLeast: 0.3)
            return gtkTextColor(at: try text()).hex
        }
        let button = Button(Self.long) {}.buttonStyle(.borderedProminent)
        let expected = try color(VStack { button }.foregroundColor(Self.red))
        for kind in Kind.allCases {
            XCTAssertEqual(try color(VStack { Presenter(kind: kind) { button } }.foregroundColor(Self.red)), expected, "\(kind)")
        }
    }

    /// A drag in the content goes on when the settings change; the content
    /// takes them when it ends, and the color and font at once.
    func testADragInTheContentGoesOn() throws {
        for kind in Kind.allCases {
            model.n = 0
            func view(_ n: Int, _ content: some View) -> AnyView {
                AnyView(VStack { content }.foregroundColor(n == 0 ? Self.red : Self.blue).textCase(n == 0 ? nil : .uppercase))
            }
            let expected = try inPlace(view(1, Text(Self.long)))
            show(Changing(model: model) { view($0, Presenter(kind: kind) { Text(Self.long) }) })
            settleWindows(atLeast: 0.3)
            let label = try text(), drag = NSObject()
            g_object_ref(gpointer(label))
            GTKViewHost.beginDrag(ObjectIdentifier(drag), widget: label)
            model.n = 1
            settleWindows(atLeast: 0.2)
            XCTAssertNotNil(gtk_widget_get_root(label), "\(kind): the dragged widget went")
            XCTAssertEqual(gtkTextColor(at: label).hex, Self.blue.hex, "\(kind)")
            GTKViewHost.endDrag(ObjectIdentifier(drag))
            settleWindows(atLeast: 0.2)
            XCTAssertEqual(try look(), expected, "\(kind)")
            g_object_unref(gpointer(label))
            tearDown()
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 300, 400)
        // With a host, as in an app.
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(Changing(model: Model()) { _ in AnyView(view) }))),
                   of: widgetPointer(window))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
    }

    private func text() throws -> Widget {
        try XCTUnwrap(descendant {
            gtk_swift_is_label($0) != 0 && String(cString: gtk_label_get_text(OpaquePointer($0))).lowercased() == Self.long.lowercased()
        }, "no text")
    }

    /// All that the settings change of the text.
    private func look() throws -> String {
        let widget = try text(), label = OpaquePointer(widget)
        let attributes = gtk_label_get_attributes(label).flatMap { pango_attr_list_to_string($0) }
        defer { g_free(attributes) }
        let font = try XCTUnwrap(pango_font_description_to_string(pango_context_get_font_description(gtk_widget_get_pango_context(widget))))
        defer { g_free(font) }
        var height: gint = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, 2000, &height, nil, nil, nil)
        return "\(String(cString: gtk_label_get_text(label)).prefix(9)) wrap \(gtk_label_get_wrap(label)) lines \(gtk_label_get_lines(label)) "
            + "… \(gtk_label_get_ellipsize(label).rawValue) justify \(gtk_label_get_justify(label).rawValue) x \(gtk_label_get_xalign(label)) "
            + "select \(gtk_label_get_selectable(label)) \(attributes.map { String(cString: $0) } ?? "") \(String(cString: font)) "
            + "\(gtkTextColor(at: widget).hex) height \(height)"
    }

    /// The first that is mapped, in any window.
    private func descendant(where isIt: (Widget) -> Bool) -> Widget? {
        func find(_ widget: Widget) -> Widget? {
            guard gtk_widget_get_mapped(widget) != 0 else { return nil }
            if isIt(widget) { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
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

private struct Changing: View {
    @SwiftOpenUI.ObservedObject var model: Model
    let content: (Int) -> AnyView
    var body: some View { content(model.n) }
}

private struct Item: Identifiable { let id = 1 }

/// With state of its own, so that it has a host of its own.
private struct Presenter<Content: View>: View {
    let kind: GTK4PresentedLookTests.Kind
    @SwiftOpenUI.State private var own = 0
    @ViewBuilder let content: () -> Content
    var body: some View {
        let _ = own
        let open = Binding.constant(true)
        switch kind {
        case .sheet: Text("presenter").sheet(isPresented: open) { content() }
        case .itemSheet: Text("presenter").sheet(item: Binding.constant(Optional(Item()))) { _ in content() }
        case .cover: Text("presenter").fullScreenCover(isPresented: open) { content() }
        case .popover: Text("presenter").popover(isPresented: open) { content() }
        }
    }
}

private struct Later: View {
    @SwiftOpenUI.ObservedObject var model: Model
    let text: String
    var body: some View { VStack { Text("first"); if model.n == 1 { Text(text) } } }
}

/// Remembers the color its shapes would have.
private struct Seen: View, PrimitiveView, GTKRenderable {
    nonisolated(unsafe) static var color: Color?
    typealias Body = Never
    var body: Never { fatalError() }
    func gtkCreateWidget() -> OpaquePointer {
        Self.color = _gtkCurrentForegroundColor
        return gtkRenderView(Color.clear)
    }
}
