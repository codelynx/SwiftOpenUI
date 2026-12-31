import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #553: a plain Text takes one line if that fits the width it is offered,
/// else as many as it needs, as in SwiftUI. Each view is laid out in a real
/// window.
final class GTK4TextWrapTests: XCTestCase {
    private let long = "The quick brown fox jumps over the lazy dog, then turns around and jumps back over it again."
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0 || gtk_init_check() != 0, "GTK not available")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.01)
    }

    /// How a Text was laid out, in its window's coordinates.
    private struct Line: CustomStringConvertible {
        var lines, x, y, width, height, textHeight: Int
        var ellipsized: Bool
        var description: String { "\(lines) lines at \(x),\(y) \(width)x\(height)\(ellipsized ? " ellipsized" : "")" }
    }

    @discardableResult
    private func show(_ view: some View, width: Int = 300, height: Int = 400) -> UnsafeMutablePointer<GtkWindow> {
        let raw = gtk_window_new()!
        let window = UnsafeMutableRawPointer(raw).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_child(window, gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))))
        gtk_window_set_default_size(window, gint(width), gint(height))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
        return window
    }

    private func labels(_ widget: UnsafeMutablePointer<GtkWidget>?) -> [UnsafeMutablePointer<GtkWidget>] {
        guard let widget, gtk_widget_get_mapped(widget) != 0 else { return [] }
        if gtk_swift_is_label(widget) != 0 { return [widget] }
        var found: [UnsafeMutablePointer<GtkWidget>] = []
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            found += labels(current)
            child = gtk_widget_get_next_sibling(current)
        }
        return found
    }

    private func asWidget(_ window: UnsafeMutablePointer<GtkWindow>) -> UnsafeMutablePointer<GtkWidget> {
        UnsafeMutableRawPointer(window).assumingMemoryBound(to: GtkWidget.self)
    }

    /// The first Text in `window` starting with `text`. It must be inside the
    /// window and as tall as its lines, unless `clipped`.
    private func text(_ text: String, in window: UnsafeMutablePointer<GtkWindow>, clipped: Bool = false,
                      line: UInt = #line) throws -> Line {
        let label = try XCTUnwrap(labels(asWidget(window)).first {
            String(cString: gtk_label_get_text(OpaquePointer($0))).hasPrefix(text)
        }, "no text \(text)", line: line)
        let layout = gtk_label_get_layout(OpaquePointer(label))!
        var textHeight: gint = 0
        pango_layout_get_pixel_size(layout, nil, &textHeight)
        var point = graphene_point_t(), origin = graphene_point_t(x: 0, y: 0)
        _ = gtk_widget_compute_point(label, gtk_window_get_child(window), &origin, &point)
        let result = Line(lines: Int(pango_layout_get_line_count(layout)), x: Int(point.x), y: Int(point.y),
                          width: Int(gtk_widget_get_width(label)), height: Int(gtk_widget_get_height(label)),
                          textHeight: Int(textHeight), ellipsized: pango_layout_is_ellipsized(layout) != 0)
        if !clipped {
            let width = Int(gtk_widget_get_width(gtk_window_get_child(window)!))
            XCTAssertGreaterThanOrEqual(result.x, 0, "\(result)", line: line)
            XCTAssertLessThanOrEqual(result.x + result.width, width, "past the window: \(result)", line: line)
            XCTAssertGreaterThanOrEqual(result.height, result.textHeight, "text cut off: \(result)", line: line)
        }
        return result
    }

    func testOneLineIfItFitsElseAsManyAsNeeded() throws {
        XCTAssertEqual(try text("Short", in: show(Text("Short"))).lines, 1)
        XCTAssertGreaterThan(try text("The", in: show(Text(long))).lines, 1)
        XCTAssertEqual(try text("The", in: show(Text(long), width: 1200)).lines, 1)
    }

    func testStacks() throws {
        // Two long texts share the row.
        var window = show(HStack(spacing: 10) { Text(long); Text("Second " + long) })
        let first = try text("The", in: window), second = try text("Second", in: window)
        XCTAssertGreaterThan(first.lines, 1)
        XCTAssertGreaterThan(second.lines, 1)
        XCTAssertEqual(Double(first.width), 145, accuracy: 2)
        XCTAssertEqual(Double(second.width), 145, accuracy: 2)

        // A short text keeps its line, whichever comes first.
        window = show(HStack { Text(long); Text("Short text") })
        XCTAssertEqual(try text("Short", in: window).lines, 1)
        XCTAssertGreaterThan(try text("The", in: window).lines, 1)
        window = show(HStack { Text("Short text"); Spacer(); Text(long) })
        XCTAssertEqual(try text("Short", in: window).lines, 1)
        XCTAssertGreaterThan(try text("The", in: window).lines, 1)

        // The higher priority is served first.
        window = show(HStack(spacing: 0) { Text(long); Text("Second text that is wide").layoutPriority(1) })
        XCTAssertEqual(try text("Second", in: window).lines, 1)

        // A view that takes any width gets its equal part.
        window = show(HStack(spacing: 0) { Text(long); Color.blue })
        XCTAssertEqual(Double(try text("The", in: window).width), 150, accuracy: 2)

        window = show(VStack(alignment: .leading) { Text(long); Text("Short text") })
        let above = try text("The", in: window), below = try text("Short", in: window)
        XCTAssertGreaterThan(above.lines, 1)
        XCTAssertEqual(below.lines, 1)
        XCTAssertGreaterThanOrEqual(below.y, above.y + above.height)

        XCTAssertGreaterThan(try text("The", in: show(ZStack { Color.blue; Text(long) })).lines, 1)
        XCTAssertGreaterThan(try text("The", in: show(ZStack { Text(long); Text("Short") })).lines, 1)
    }

    /// A row given just the width it asks for: every text stays on its line,
    /// though the longest is wider than an equal part.
    func testRowThatFitsExactly() throws {
        let window = show(VStack(alignment: .leading) {
            HStack(spacing: 8) {
                Text("8").padding(8)
                Text("H16").padding(.horizontal, 16)
                Text("Mixed").padding(.leading, 12)
            }
        })
        XCTAssertEqual(try text("H16", in: window).lines, 1)
        XCTAssertEqual(try text("Mixed", in: window).lines, 1)
    }

    func testListsAndLazyRows() throws {
        struct Row: View {
            let index: Int, long: String
            var body: some View { HStack { Text("Row \(index) " + long); Spacer(); Text("End\(index)") } }
        }
        func check(_ view: some View, _ name: String, line: UInt = #line) throws {
            let window = show(view)
            let first = try text("Row 0", in: window, line: line), second = try text("Row 1", in: window, line: line)
            XCTAssertGreaterThan(first.lines, 1, name, line: line)
            XCTAssertGreaterThanOrEqual(second.y, first.y + first.height, "\(name): rows overlap", line: line)
            XCTAssertEqual(try text("End0", in: window, line: line).lines, 1, name, line: line)
        }
        try check(List { ForEach(0..<5, id: \.self) { Row(index: $0, long: self.long) } }, "List")
        try check(List { ForEach(0..<500, id: \.self) { Row(index: $0, long: self.long) } }, "long List")
        try check(LazyVStack { ForEach(0..<50, id: \.self) { Row(index: $0, long: self.long) } }, "LazyVStack")
        try check(ScrollView { VStack { ForEach(0..<5, id: \.self) { Row(index: $0, long: self.long) } } }, "ScrollView")
    }

    func testGrids() throws {
        var window = show(Grid(horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow { Text("Name"); Text(long) }
            GridRow { Text("Other"); Text("Short") }
        })
        XCTAssertEqual(try text("Name", in: window).lines, 1)
        let cell = try text("The", in: window)
        XCTAssertGreaterThan(cell.lines, 1)
        XCTAssertGreaterThanOrEqual(try text("Short", in: window).y, cell.y + cell.height)

        window = show(Grid {
            GridRow { Text(long).gridCellColumns(2) }
            GridRow { Text("Left"); Text("Right") }
        })
        XCTAssertGreaterThan(try text("The", in: window).lines, 1)
        XCTAssertEqual(try text("Right", in: window).lines, 1)

        window = show(LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
            ForEach(0..<6, id: \.self) { Text("Cell \($0) " + self.long) }
        })
        let first = try text("Cell 0", in: window), below = try text("Cell 2", in: window)
        XCTAssertGreaterThan(first.lines, 1)
        XCTAssertGreaterThanOrEqual(below.y, first.y + first.height)
    }

    /// Sideways there is room for any width.
    func testScrollViewDirections() throws {
        XCTAssertGreaterThan(try text("The", in: show(ScrollView { Text(long) })).lines, 1)
        for axes: Axis in [.horizontal, [.horizontal, .vertical]] {
            XCTAssertEqual(try text("The", in: show(ScrollView(axes) { Text(long) }), clipped: true).lines, 1)
        }
        let row = show(ScrollView(.horizontal) { HStack { Text(long); Text("Second " + long) } })
        XCTAssertEqual(try text("The", in: row, clipped: true).lines, 1)
        XCTAssertEqual(try text("Second", in: row, clipped: true).lines, 1)
        let lazy = show(LazyHStack { ForEach(0..<5, id: \.self) { Text("Item \($0) " + self.long) } })
        XCTAssertEqual(try text("Item 0", in: lazy, clipped: true).lines, 1)
        // As wide as its content, up to the row's width.
        let beside = show(HStack { ScrollView { Text("Short text") }; Color.blue })
        XCTAssertEqual(try text("Short", in: beside).lines, 1)
    }

    func testFrames() throws {
        func width(_ view: some View, line: UInt = #line) throws -> Int {
            let result = try text("The", in: show(view, width: 600), line: line)
            XCTAssertGreaterThan(result.lines, 1, line: line)
            return result.width
        }
        XCTAssertEqual(try width(Text(long).frame(width: 200)), 200)
        XCTAssertEqual(try width(Text(long).frame(maxWidth: 200)), 200)
        XCTAssertEqual(try width(Text(long).frame(width: 200, height: 300)), 200)
        XCTAssertEqual(try width(Text(long).frame(maxWidth: .infinity).frame(width: 200)), 200)
        XCTAssertEqual(try width(Text(long).frame(width: 200).frame(maxHeight: .infinity)), 200)
        XCTAssertEqual(try width(Text(long).frame(minWidth: 100, maxWidth: 200, maxHeight: .infinity)), 200)
        XCTAssertEqual(try width(VStack { Text(long); Spacer() }.frame(width: 200)), 200)
        XCTAssertEqual(try width(HStack { Text(long); Spacer() }.frame(maxWidth: 200)), 192)
        XCTAssertEqual(try width(Text(long).padding(20).background(Color.blue).frame(width: 200)), 160)
        // Two equal columns.
        let window = show(HStack(spacing: 0) {
            Text(long).frame(maxWidth: .infinity)
            Text("Short").frame(maxWidth: .infinity)
        })
        XCTAssertEqual(Double(try text("The", in: window).width), 150, accuracy: 1)
        // Only the height is set: the width is still the window's.
        XCTAssertGreaterThan(try text("The", in: show(Text(long).frame(height: 200))).lines, 1)
    }

    func testModifiersThatLimitLines() throws {
        var line = try text("The", in: show(Text(long).lineLimit(1)))
        XCTAssertEqual(line.lines, 1); XCTAssertTrue(line.ellipsized)
        line = try text("The", in: show(Text(long).lineLimit(2), width: 200))
        XCTAssertEqual(line.lines, 2); XCTAssertTrue(line.ellipsized)
        line = try text("The", in: show(Text(long).lineLimit(1).truncationMode(.middle)))
        XCTAssertEqual(line.lines, 1); XCTAssertTrue(line.ellipsized)
        line = try text("The", in: show(HStack { Text(long).lineLimit(1); Text("Short") }))
        XCTAssertEqual(line.lines, 1); XCTAssertTrue(line.ellipsized)
        line = try text("The", in: show(Text(long).lineLimit(nil)))
        XCTAssertGreaterThan(line.lines, 1); XCTAssertFalse(line.ellipsized)
        // Its ideal width, past the frame.
        XCTAssertEqual(try text("The", in: show(Text(long).fixedSize().frame(width: 200)), clipped: true).lines, 1)
        XCTAssertGreaterThan(try text("The", in: show(
            Text(long).fixedSize(horizontal: false, vertical: true).frame(width: 200))).lines, 1)
        let window = show(Text(long).multilineTextAlignment(.trailing))
        XCTAssertGreaterThan(try text("The", in: window).lines, 1)
        XCTAssertEqual(gtk_label_get_justify(OpaquePointer(labels(asWidget(window))[0])), GTK_JUSTIFY_RIGHT)
    }

    /// Where the "…" goes says nothing about the number of lines.
    func testTruncationModeAlone() throws {
        for mode in [TruncationMode.head, .middle, .tail] {
            let line = try text("The", in: show(Text(long).truncationMode(mode).frame(width: 200)))
            XCTAssertGreaterThan(line.lines, 2, "\(mode)"); XCTAssertFalse(line.ellipsized, "\(mode)")
            let cut = try text("The", in: show(Text(long).lineLimit(2).truncationMode(mode).frame(width: 200)))
            XCTAssertEqual(cut.lines, 2, "\(mode)"); XCTAssertTrue(cut.ellipsized, "\(mode)")
        }
        XCTAssertEqual(try text("The", in: show(Text(long).truncationMode(.tail).lineLimit(1))).lines, 1)
        XCTAssertEqual(try text("Short", in: show(Text("Short").truncationMode(.tail))).lines, 1)
    }

    /// In a frame with a height: the lines that fit, with "…" if some are missing.
    func testFramesWithAHeight() throws {
        let long = self.long + " " + self.long
        func check(_ name: String, _ lines: ClosedRange<Int>, _ height: Int, cut: Bool = true, _ view: some View,
                   line: UInt = #line) throws {
            let result = try text("The", in: show(view), line: line)
            XCTAssertTrue(lines.contains(result.lines), "\(name): \(result)", line: line)
            XCTAssertEqual(result.ellipsized, cut, "\(name): \(result)", line: line)
            if cut { XCTAssertLessThanOrEqual(result.height, height, "\(name): \(result)", line: line) }
        }
        try check("one", 1...1, 30, Text(long).frame(width: 200, height: 30))
        try check("three", 3...3, 60, Text(long).frame(width: 200, height: 60))
        try check("all", 5...8, 300, cut: false, Text(long).frame(width: 200, height: 300))
        try check("less than a line", 1...1, 19, Text(long).frame(width: 200, height: 10))
        try check("height only", 1...1, 30, Text(long).frame(height: 30))
        try check("greatest height", 1...1, 30, Text(long).frame(maxHeight: 30))
        try check("any width", 1...1, 30, Text(long).frame(maxWidth: .infinity, maxHeight: 30))
        try check("padded", 1...1, 30, Text(long).padding(8).frame(width: 200, height: 40))
        try check("frame in a frame", 1...1, 30, Text(long).frame(width: 200).frame(height: 30))
        try check("limit", 2...2, 60, Text(long).lineLimit(2).frame(width: 200, height: 60))
        try check("limit outside", 2...2, 60, Text(long).frame(width: 200, height: 60).lineLimit(2))
        try check("no limit outside", 3...3, 60, Text(long).frame(width: 200, height: 60).lineLimit(nil))
        try check("mode", 3...3, 60, Text(long).truncationMode(.middle).frame(width: 200, height: 60))
        try check("mode outside", 3...3, 60, Text(long).frame(width: 200, height: 60).truncationMode(.head))
        try check("font", 1...1, 60, Text(long).font(.largeTitle).frame(width: 200, height: 60))
        try check("font outside", 1...1, 60, Text(long).frame(width: 200, height: 60).font(.largeTitle))
        try check("small font outside", 4...5, 60, Text(long + long).frame(width: 200, height: 60).font(.caption2))
        try check("fixed size", 5...8, 300, cut: false,
                  Text(long).fixedSize(horizontal: false, vertical: true).frame(width: 200, height: 30))
        let short = try text("Short", in: show(Text("Short").frame(width: 200, height: 30)))
        XCTAssertEqual(short.lines, 1); XCTAssertFalse(short.ellipsized); XCTAssertLessThan(short.width, 60)
    }

    /// A text that could be shortened is as wide as it always was.
    func testShortTextsKeepTheirWidth() throws {
        func width(_ view: some View) throws -> Line { try text("0", in: show(view)) }
        let plain = try width(Text("0"))
        let framed = try width(Text("0").frame(width: 24, height: 24))
        XCTAssertEqual(framed.width, plain.width)
        XCTAssertFalse(framed.ellipsized)
        XCTAssertEqual(Double(framed.x) + Double(framed.width) / 2, 150, accuracy: 1)
        for button in [AnyView(Button("0") {}), AnyView(Button { } label: { Text("0").padding(4) })] {
            for style in [ButtonStyleType.automatic, .bordered, .borderedProminent] {
                let window = show(HStack { button; Text("after") }.buttonStyle(style))
                let title = try text("0", in: window), after = try text("after", in: window)
                XCTAssertFalse(title.ellipsized, "\(style)")
                // GTK's least width of a button, and its padding.
                XCTAssertLessThan(after.x - title.x - title.width, 30, "\(style)")
                XCTAssertLessThanOrEqual(title.width, 18, "\(style)")
            }
        }
    }

    /// A button drawn as one keeps its title on one line, shortened to the
    /// width it is offered; a plain one is laid out as its label.
    func testButtonsAndTitleBars() throws {
        for style in [ButtonStyleType.automatic, .bordered, .borderedProminent] {
            for button in [AnyView(Button(long) {}), AnyView(Button { } label: { Text(long).padding(4) })] {
                for view in [AnyView(button), AnyView(button.frame(width: 200)),
                             AnyView(HStack { Text("Short"); button }), AnyView(List { button })] {
                    let window = show(view.buttonStyle(style))
                    let line = try text("The", in: window)
                    XCTAssertEqual(line.lines, 1, "\(style)"); XCTAssertTrue(line.ellipsized, "\(style): \(line)")
                    XCTAssertGreaterThan(line.width, 100, "\(style): \(line)")
                    XCTAssertEqual(gtk_widget_get_width(gtk_window_get_child(window)), 300, "\(style)")
                }
            }
            XCTAssertFalse(try text("OK", in: show(HStack { Text(long); Button("OK") {} }.buttonStyle(style))).ellipsized)
            XCTAssertFalse(try text("The", in: show(Button(long) {}.buttonStyle(style), width: 1200)).ellipsized)
        }
        for button in [AnyView(Button(long) {}), AnyView(Button { } label: { Text(long).padding(4) })] {
            let line = try text("The", in: show(button.buttonStyle(.plain)))
            XCTAssertGreaterThan(line.lines, 1); XCTAssertFalse(line.ellipsized)
        }

        let widget = widgetFromOpaque(gtkRenderView(NavigationStack {
            Text(long).toolbar { ToolbarItem { Text("Item " + self.long) } }
        }))
        let bar = try XCTUnwrap(findTitlebar(in: widget))
        g_object_ref_sink(gpointer(widget)); defer { g_object_unref(gpointer(widget)) }
        func wrapping(_ widget: UnsafeMutablePointer<GtkWidget>) -> [Bool] {
            if gtk_swift_is_label(widget) != 0 { return [gtk_label_get_wrap(OpaquePointer(widget)) != 0] }
            var found: [Bool] = [], child = gtk_widget_get_first_child(widget)
            while let current = child { found += wrapping(current); child = gtk_widget_get_next_sibling(current) }
            return found
        }
        XCTAssertFalse(wrapping(bar).isEmpty)
        XCTAssertFalse(wrapping(bar).contains(true))
    }

    /// A NavigationLink's title stays on one line, cut to the width; with the
    /// plain style, and in a List's row, it wraps, as in SwiftUI.
    func testNavigationLinkTitles() throws {
        let links: [(String, AnyView)] = [
            ("title", AnyView(NavigationLink(long) { Text("page") })),
            ("value", AnyView(NavigationLink(long, value: 1))),
            ("text label", AnyView(NavigationLink { Text("page") } label: { Text(long) })),
            ("custom label", AnyView(NavigationLink { Text("page") } label: { Text(long).padding(4) })),
        ]
        for (name, link) in links {
            func line(_ view: some View, width: Int = 300) throws -> Line {
                let window = show(NavigationStack { view }, width: width)
                XCTAssertEqual(Int(gtk_widget_get_width(gtk_window_get_child(window))), width, name)
                return try text("The", in: window)
            }
            for view in [AnyView(link), AnyView(VStack { Text("Short"); link }), AnyView(link.frame(width: 200)),
                         AnyView(ScrollView { link })] {
                let line = try line(view)
                XCTAssertEqual(line.lines, 1, name); XCTAssertTrue(line.ellipsized, "\(name): \(line)")
                XCTAssertGreaterThan(line.width, 100, "\(name): \(line)")
            }
            XCTAssertFalse(try line(link, width: 1200).ellipsized, name)
            let lazy = List { ForEach(0..<600, id: \.self) { _ in link } }
            for view in [AnyView(link.buttonStyle(.plain)), AnyView(List { link }), AnyView(lazy),
                         AnyView(List { VStack { link; Text("Short") } })] {
                let line = try line(view)
                XCTAssertGreaterThan(line.lines, 1, name); XCTAssertFalse(line.ellipsized, "\(name): \(line)")
            }
        }
    }

    private func click(_ title: String, in window: UnsafeMutablePointer<GtkWindow>) throws {
        let label = try XCTUnwrap(labels(asWidget(window)).first {
            String(cString: gtk_label_get_text(OpaquePointer($0))) == title
        }, "no \(title)")
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(gtk_widget_get_ancestor(label, gtk_button_get_type())))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
        settleWindows(atLeast: 0.5)
    }

    /// The lines of the first label starting with "The" in any window.
    private func lineInAnyWindow() -> (lines: Int, ellipsized: Bool)? {
        let all = gtk_window_list_toplevels()
        defer { g_list_free(all) }
        var node = all
        while let current = node {
            let window = current.pointee.data.assumingMemoryBound(to: GtkWidget.self)
            for label in labels(window) where String(cString: gtk_label_get_text(OpaquePointer(label))).hasPrefix("The") {
                let layout = gtk_label_get_layout(OpaquePointer(label))!
                return (Int(pango_layout_get_line_count(layout)), pango_layout_is_ellipsized(layout) != 0)
            }
            node = current.pointee.next
        }
        return nil
    }

    /// Links beside other views, in an outline's rows and in a toolbar.
    func testNavigationLinksInOtherPlaces() throws {
        struct Node { let id: String; var children: [Node]? = nil }
        let link = NavigationLink(long) { Text("page") }
        let beside = try text("The", in: show(NavigationStack { HStack { Text("Short"); link } }))
        XCTAssertEqual(beside.lines, 1); XCTAssertTrue(beside.ellipsized)
        let outline = try text("The", in: show(NavigationStack {
            List { OutlineGroup([Node(id: "a")], id: \.id, children: \.children) { _ in link } }
        }))
        XCTAssertGreaterThan(outline.lines, 1); XCTAssertFalse(outline.ellipsized)

        let widget = widgetFromOpaque(gtkRenderView(NavigationStack { Text("page").toolbar { ToolbarItem { link } } }))
        g_object_ref_sink(gpointer(widget)); defer { g_object_unref(gpointer(widget)) }
        let bar = try XCTUnwrap(findTitlebar(in: widget))
        func titles(_ widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
            if gtk_swift_is_label(widget) != 0 { return [widget] }
            var found: [UnsafeMutablePointer<GtkWidget>] = [], child = gtk_widget_get_first_child(widget)
            while let current = child { found += titles(current); child = gtk_widget_get_next_sibling(current) }
            return found
        }
        let title = try XCTUnwrap(titles(bar).first { String(cString: gtk_label_get_text(OpaquePointer($0))) == long })
        XCTAssertEqual(gtk_label_get_wrap(OpaquePointer(title)), 0)
        XCTAssertEqual(gtk_label_get_ellipsize(OpaquePointer(title)), PANGO_ELLIPSIZE_NONE)
    }

    /// What a List's row opens isn't in the row: a page, by destination or by
    /// value, and a sheet.
    func testLinksOpenedFromAListRow() throws {
        let link = NavigationLink(long) { Text("page") }
        let pages = [
            show(NavigationStack { List { NavigationLink("Open") { link } } }),
            show(NavigationStack {
                List { NavigationLink("Open", value: 1) }.navigationDestination(for: Int.self) { _ in link }
            }),
            show(NavigationStack {
                List { NavigationLink("Open", value: 1).navigationDestination(for: Int.self) { _ in link } }
            }),
        ]
        for (index, window) in pages.enumerated() {
            try click("Open", in: window)
            let line = try text("The", in: window)
            XCTAssertEqual(line.lines, 1, "\(index)"); XCTAssertTrue(line.ellipsized, "\(index)")
        }
        while let window = windows.popLast() { gtk_window_destroy(window) }

        struct Row: View {
            let link: NavigationLink<Text>
            @State var open = false
            var body: some View {
                Button("Open") { open = true }.sheet(isPresented: $open) { link.frame(width: 200) }
            }
        }
        let presenter = show(List { Row(link: link) })
        try click("Open", in: presenter)
        let sheet = try XCTUnwrap(lineInAnyWindow(), "no sheet")
        XCTAssertEqual(sheet.lines, 1); XCTAssertTrue(sheet.ellipsized)
    }

    /// Nor is a window opened from a List's row, or from a toolbar.
    func testWindowsOpenedFromAListRowOrToolbar() throws {
        XCTAssertNil(g_application_get_default())
        let app = try XCTUnwrap(gtk_application_new(nil, GApplicationFlags(rawValue: 1 << 5)) /* non-unique */)
        defer { g_object_unref(gpointer(app)) }
        XCTAssertNotEqual(g_application_register(UnsafeMutableRawPointer(app).assumingMemoryBound(to: GApplication.self), nil, nil), 0)

        let before = getCurrentEnvironment()
        defer { setCurrentEnvironment(before) }
        var row = before, toolbar = before
        row.gtkIsInListRow = true
        toolbar.gtkTextStaysOnOneLine = true
        for (environment, wraps, view) in [(row, false, AnyView(NavigationLink(long) { Text("page") })),
                                           (toolbar, true, AnyView(Text(long)))] {
            setCurrentEnvironment(environment)
            let handle = try XCTUnwrap(GTK4Backend.openStandaloneWindow(title: "", width: 300, height: 300) { view })
            settleWindows(atLeast: 0.3)
            let line = try XCTUnwrap(lineInAnyWindow())
            XCTAssertEqual(line.lines > 1, wraps); XCTAssertEqual(line.ellipsized, !wraps)
            handle.close()
            settleWindows(atLeast: 0.1)
        }
    }

    /// A title refreshed in place still wraps, keeping the button and focus.
    func testPlainButtonTitleUpdatesKeepWrapping() throws {
        final class Model: SwiftOpenUI.ObservableObject {
            @SwiftOpenUI.Published var title = "Short"
            var saved = ""
        }
        struct Content: View {
            @ObservedObject var model: Model
            var body: some View {
                let title = model.title
                return Button(title) { model.saved = title }
            }
        }
        let model = Model()
        let window = show(Content(model: model).buttonStyle(.plain))
        let label = try XCTUnwrap(labels(gtk_window_get_child(window)).first)
        let button = try XCTUnwrap(gtk_widget_get_ancestor(label, gtk_button_get_type()))
        g_object_ref(gpointer(button)); defer { g_object_unref(gpointer(button)) }
        XCTAssertNotEqual(gtk_widget_grab_focus(button), 0)
        for title in [long, "Short again", "The longer title: " + long] {
            model.title = title
            settleWindows(atLeast: 0.1)
            XCTAssertEqual(gtk_widget_get_width(gtk_window_get_child(window)), 300)
            let current = try XCTUnwrap(labels(gtk_window_get_child(window)).first)
            XCTAssertEqual(gtk_widget_get_ancestor(current, gtk_button_get_type()), button)
            XCTAssertEqual(gtk_widget_is_focus(button), 1)
            let result = try text(title, in: window)
            if title == "Short again" { XCTAssertEqual(result.lines, 1) }
            else { XCTAssertGreaterThan(result.lines, 1) }
            let id = try XCTUnwrap(GTKButtonBox.id(of: button))
            try XCTUnwrap(GTKButtonBox.live(id)).perform()
            XCTAssertEqual(model.saved, title)
        }
    }

    func testResizingTheWindow() throws {
        let window = show(VStack { Text(long); Text("Short") })
        let narrow = try text("The", in: window).lines
        XCTAssertGreaterThan(narrow, 1)
        gtk_window_set_default_size(window, 1200, 400)
        settleWindows(atLeast: 0.3)
        XCTAssertEqual(try text("The", in: window).lines, 1)
        gtk_window_set_default_size(window, 300, 400)
        settleWindows(atLeast: 0.3)
        XCTAssertEqual(try text("The", in: window).lines, narrow)
    }

    /// A window without a size of its own opens as wide as the text on one line.
    func testWindowOpensAtItsContentsSize() throws {
        XCTAssertEqual(try text("Some", in: show(Text("Some text of a window"), width: -1, height: -1)).lines, 1)
        XCTAssertEqual(try text("Some", in: show(
            HStack { Text("Some text"); Text("Other text") }.padding(), width: -1, height: -1)).lines, 1)
    }

    /// A sheet opens at its own size, not as wide as its text.
    func testSheet() throws {
        let before = Set(topLevels())
        let window = show(Text("Under").sheet(isPresented: .constant(true)) { VStack { Text(long); Text("Short") } })
        settleWindows(atLeast: 0.2)
        let sheet = try XCTUnwrap(topLevels().first { !before.contains($0) && $0 != window })
        XCTAssertGreaterThan(try text("The", in: sheet).lines, 1)
        XCTAssertEqual(try text("Short", in: sheet).lines, 1)
        XCTAssertEqual(gtk_widget_get_width(asWidget(sheet)), 400)
        windows.append(sheet)
    }

    private func topLevels() -> [UnsafeMutablePointer<GtkWindow>] {
        let list = gtk_window_get_toplevels()!
        return (0..<g_list_model_get_n_items(list)).compactMap { index in
            guard let item = g_list_model_get_item(list, index) else { return nil }
            g_object_unref(item)
            return item.assumingMemoryBound(to: GtkWindow.self)
        }
    }

    func testPosition() throws {
        let window = show(ZStack(alignment: .topLeading) {
            Color.blue
            Text("Placed text").position(x: 150, y: 100)
        })
        let line = try text("Placed", in: window)
        XCTAssertEqual(line.lines, 1)
        XCTAssertEqual(Double(line.x) + Double(line.width) / 2, 150, accuracy: 1.5)
    }

    /// A text changed in place gets the lines it now needs.
    func testChangingTheText() throws {
        final class Model: SwiftOpenUI.ObservableObject { @SwiftOpenUI.Published var text = "The" }
        struct Content: View {
            @ObservedObject var model: Model
            var body: some View { VStack { HStack { Text(model.text); Text("Side") }; Text("Below") } }
        }
        let model = Model()
        let window = show(Content(model: model))
        XCTAssertEqual(try text("The", in: window).lines, 1)
        model.text = long
        settleWindows(atLeast: 0.3)
        let changed = try text("The", in: window)
        XCTAssertGreaterThan(changed.lines, 1)
        XCTAssertGreaterThanOrEqual(try text("Below", in: window).y, changed.y + changed.height)
    }
}
