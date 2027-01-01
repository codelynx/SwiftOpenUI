import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Of two text settings on one view the inner one wins, as in SwiftUI (#644).
/// Each view must look like the one with the setting that wins alone. Real
/// mapped windows.
final class GTK4InnerTextSettingsTests: XCTestCase {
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

    private static let text = AnyView(Text("The Quick brown fox jumps over the lazy dog, then turns around and jumps back over it again"))
    private static let symbol = AnyView(Image(systemName: "star"))

    private struct Pair {
        let name: String
        var view = GTK4InnerTextSettingsTests.text
        let inner, outer: Setting
    }

    private static let pairs: [Pair] = [
        Pair(name: "title in caption", inner: { AnyView($0.font(.title)) }, outer: { AnyView($0.font(.caption)) }),
        Pair(name: "caption in title", inner: { AnyView($0.font(.caption)) }, outer: { AnyView($0.font(.title)) }),
        Pair(name: "title in headline", inner: { AnyView($0.font(.title)) }, outer: { AnyView($0.font(.headline)) }),
        Pair(name: "headline in title", inner: { AnyView($0.font(.headline)) }, outer: { AnyView($0.font(.title)) }),
        Pair(name: "symbol", view: symbol, inner: { AnyView($0.font(.title)) }, outer: { AnyView($0.font(.caption)) }),
        Pair(name: "bold in light", inner: { AnyView($0.bold()) }, outer: { AnyView($0.fontWeight(.light)) }),
        Pair(name: "light in bold", inner: { AnyView($0.fontWeight(.light)) }, outer: { AnyView($0.bold()) }),
        Pair(name: "light in black", inner: { AnyView($0.fontWeight(.light)) }, outer: { AnyView($0.fontWeight(.black)) }),
        Pair(name: "spacing", inner: { AnyView($0.lineSpacing(2)) }, outer: { AnyView($0.lineSpacing(12)) }),
        Pair(name: "alignment", inner: { AnyView($0.multilineTextAlignment(.trailing)) }, outer: { AnyView($0.multilineTextAlignment(.center)) }),
        Pair(name: "upper in lower", inner: { AnyView($0.textCase(.uppercase)) }, outer: { AnyView($0.textCase(.lowercase)) }),
        Pair(name: "no case in upper", inner: { AnyView($0.textCase(nil)) }, outer: { AnyView($0.textCase(.uppercase)) }),
        Pair(name: "truncation", view: AnyView(text.lineLimit(1)), inner: { AnyView($0.truncationMode(.head)) },
             outer: { AnyView($0.truncationMode(.middle)) }),
        Pair(name: "no underline in underline", inner: { AnyView($0.underline(false)) }, outer: { AnyView($0.underline()) }),
        Pair(name: "underline in none", inner: { AnyView($0.underline()) }, outer: { AnyView($0.underline(false)) }),
        Pair(name: "no strikethrough in strikethrough", inner: { AnyView($0.strikethrough(false)) }, outer: { AnyView($0.strikethrough()) }),
        Pair(name: "strikethrough in none", inner: { AnyView($0.strikethrough()) }, outer: { AnyView($0.strikethrough(false)) }),
    ]

    /// Where the outer setting is, with the same widgets around the view for the inner one alone.
    private static let places: [(name: String, around: Setting)] = [
        ("directly", { $0 }), ("in a Group", { view in AnyView(Group { view }) }), ("in a stack", { view in AnyView(VStack { view }) }),
    ]

    /// The pairs are split among tests.
    private func checkPairs(_ range: Range<Int>) throws {
        for pair in Self.pairs[range] {
            for (place, around) in Self.places {
                let inner = try look(around(pair.inner(pair.view)))
                XCTAssertNotEqual(inner, try look(pair.outer(around(pair.view))), "\(pair.name), \(place): no difference to see")
                XCTAssertEqual(inner, try look(pair.outer(around(pair.inner(pair.view)))), "\(pair.name), \(place)")
            }
        }
    }

    func testFonts() throws { try checkPairs(0..<5) }
    func testWeights() throws { try checkPairs(5..<8) }
    func testParagraphs() throws { try checkPairs(8..<13) }
    func testLines() throws { try checkPairs(13..<17) }

    /// Settings of different kinds all apply, in any order. A weight holds
    /// for any font.
    func testMixed() throws {
        func font(_ view: some View) throws -> String {
            show(VStack { view })
            defer { tearDown() }
            return try fontOfText()
        }
        let text = Text("text")
        let light = try font(text.fontWeight(.light)), headline = try font(text.font(.headline))
        let regular = try font(text)
        XCTAssertNotEqual(light, headline)
        XCTAssertNotEqual(light, regular)
        for (name, view, expected) in [
            ("light in headline", AnyView(text.fontWeight(.light).font(.headline)), light),
            ("headline in light", AnyView(text.font(.headline).fontWeight(.light)), light),
            ("light in headline, stack", AnyView(VStack { text.fontWeight(.light) }.font(.headline)), light),
            ("headline in light, stack", AnyView(VStack { text.font(.headline) }.fontWeight(.light)), light),
            ("regular in headline", AnyView(text.fontWeight(.regular).font(.headline)), regular),
            ("title in light in headline", AnyView(VStack { VStack { text.font(.title) }.fontWeight(.light) }.font(.headline)),
             try font(text.font(.title).fontWeight(.light))),
            ("bold in title", AnyView(VStack { text.bold() }.font(.title)), try font(text.font(.title).bold())),
            ("italic in bold in title", AnyView(text.italic().bold().font(.title)), try font(text.font(.title).bold().italic())),
            ("three fonts", AnyView(text.font(.caption).font(.title).font(.headline)), try font(text.font(.caption))),
        ] as [(String, AnyView, String)] {
            XCTAssertEqual(try font(view), expected, name)
        }
    }

    /// Either one changes, and the inner one goes away.
    func testARebuild() throws {
        for pair in [0, 3, 5, 8, 9, 10, 12, 13].map({ Self.pairs[$0] }) {
            for (place, around) in Self.places {
                let inner = try look(around(pair.inner(pair.view))), outer = try look(pair.outer(around(pair.view)))
                show(Changing { n in
                    switch n {
                    case 0: pair.outer(around(pair.inner(pair.view)))
                    case 1: pair.outer(around(pair.view))
                    case 2: pair.inner(around(pair.outer(pair.view)))
                    default: around(pair.inner(pair.view))
                    }
                })
                for (n, expected) in [(0, inner), (1, outer), (0, inner), (2, outer), (3, inner), (1, outer)] {
                    number?.wrappedValue = n
                    settleWindows(atLeast: 0.05)
                    XCTAssertEqual(try picture(), expected, "\(pair.name), \(place), \(n)")
                }
                tearDown()
            }
        }
    }

    /// The font changes in a view that rebuilds itself below another font.
    func testAViewThatRebuildsItself() throws {
        for weight in [nil, FontWeight.light] as [FontWeight?] {
            let inner = Changing { n in VStack { Text("text").font(n == 1 ? .title : .headline) } }
            show(VStack { if let weight { inner.fontWeight(weight).font(.largeTitle) } else { inner.font(.largeTitle) } })
            var fonts: [String] = []
            for n in [0, 1, 0] {
                number?.wrappedValue = n
                settleWindows(atLeast: 0.05)
                fonts.append(try fontOfText())
            }
            tearDown()
            func font(_ font: Font) throws -> String {
                let text = Text("text").font(font)
                show(VStack { if let weight { text.fontWeight(weight) } else { text } })
                defer { tearDown() }
                return try fontOfText()
            }
            let (title, headline) = (try font(.title), try font(.headline))
            XCTAssertEqual(fonts, [headline, title, headline])
        }
    }

    /// A page has the font around its stack, and a font in it wins over that.
    func testAPage() throws {
        show(NavigationStack { NavigationLink("open") { Text("text").font(.title) } }.font(.headline))
        let button = try XCTUnwrap(gtk_widget_get_ancestor(try XCTUnwrap(find("open")), gtk_button_get_type()))
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
        settleWindows(atLeast: 0.4)
        let page = try fontOfText()
        tearDown()
        show(Text("text").font(.title))
        XCTAssertEqual(page, try fontOfText())
    }

    /// What is shown elsewhere doesn't inherit the font, nor does a font in it
    /// take that into account: a toolbar item, a sheet and a popover.
    func testShownElsewhere() throws {
        try checkShownElsewhere(Text("text").font(.headline))
        try checkShownElsewhere(Text("text"))
    }

    private func checkShownElsewhere(_ text: some View) throws {
        let on = Binding.constant(true)
        func views(_ around: @escaping Setting) -> [(name: String, view: AnyView)] {
            [("toolbar", around(AnyView(NavigationStack { Text("page").toolbar { ToolbarItem { text } } }))),
             ("split view", around(AnyView(NavigationSplitView { Text("side") } detail: { Text("page").toolbar { ToolbarItem { text } } }))),
             ("sheet", around(AnyView(Text("page").sheet(isPresented: on) { text }))),
             ("popover", around(AnyView(Text("page").popover(isPresented: on) { text })))]
        }
        let arounds: [Setting] = [{ $0 }, { AnyView($0.fontWeight(.light)) }, { AnyView($0.font(.largeTitle)) },
                                  { AnyView($0.font(.system(size: 20, weight: .black))) }]
        let fonts = try arounds.map { around in
            try views(around).map { name, view in
                show(Changing { _ in view })
                settleWindows(atLeast: 0.3)
                defer { tearDown() }
                return "\(name): \(try fontOfText(anywhere: true))"
            }
        }
        XCTAssertEqual(fonts[1], fonts[0])
        XCTAssertEqual(fonts[2], fonts[0])
        XCTAssertEqual(fonts[3], fonts[0])
    }

    // MARK: - Helpers

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 300, 400)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))), of: widgetPointer(window))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
    }

    /// The label `text` in the window's content, or `anywhere`: in its title
    /// bar, a popover or a sheet too.
    private func find(_ text: String, anywhere: Bool = false) -> Widget? {
        func find(_ widget: Widget) -> Widget? {
            if gtk_swift_is_label(widget) != 0, String(cString: gtk_label_get_text(OpaquePointer(widget))) == text { return widget }
            // A label too: a popover on it is its child.
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if gtk_widget_get_mapped(current) != 0, let found = find(current) { return found }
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

    /// The font the label "text" is drawn in.
    private func fontOfText(anywhere: Bool = false) throws -> String {
        let label = try XCTUnwrap(find("text", anywhere: anywhere))
        let description = try XCTUnwrap(pango_context_get_font_description(gtk_widget_get_pango_context(label)))
        let string = try XCTUnwrap(pango_font_description_to_string(description))
        defer { g_free(string) }
        return String(cString: string)
    }

    private func look(_ view: AnyView) throws -> [UInt8] {
        show(Changing { _ in view })
        defer { tearDown() }
        return try picture()
    }

    private func picture() throws -> [UInt8] {
        try pixels(try XCTUnwrap(gtk_window_get_child(try XCTUnwrap(windows.last)))).bytes
    }

    /// What `widget` draws, as red, green, blue and alpha, premultiplied; with
    /// `margin` points around it.
    private func pixels(_ widget: Widget, margin: Int = 0) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let width = Int(gtk_widget_get_width(widget)) + 2 * margin, height = Int(gtk_widget_get_height(widget)) + 2 * margin
        let paintable = try XCTUnwrap(gtk_widget_paintable_new(widget)), snapshot = try XCTUnwrap(gtk_snapshot_new())
        defer { g_object_unref(gpointer(paintable)) }
        gdk_paintable_snapshot(paintable, snapshot, Double(width - 2 * margin), Double(height - 2 * margin))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let node = gtk_snapshot_free_to_node(snapshot) else { return (width, height, bytes) }
        defer { gsk_render_node_unref(node) }
        let renderer = try XCTUnwrap(gtk_native_get_renderer(try XCTUnwrap(gtk_widget_get_native(widget))))
        var area = graphene_rect_t()
        graphene_rect_init(&area, Float(-margin), Float(-margin), Float(width), Float(height))
        let texture = try XCTUnwrap(gsk_renderer_render_texture(renderer, node, &area))
        defer { g_object_unref(gpointer(texture)) }
        // BGRA, premultiplied.
        bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
        return (width, height, bytes)
    }
}

nonisolated(unsafe) private var number: Binding<Int>?

private struct Changing<Content: View>: View {
    @State private var n = 0
    @ViewBuilder let content: (Int) -> Content
    var body: some View {
        let _ = number = $n
        content(n)
    }
}
