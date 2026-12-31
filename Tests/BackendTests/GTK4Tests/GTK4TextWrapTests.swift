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

    /// A button drawn as one keeps its title on one line; a plain one is laid
    /// out as its label.
    func testButtonsAndTitleBars() throws {
        XCTAssertEqual(try text("The", in: show(Button(long) {}), clipped: true).lines, 1)
        XCTAssertEqual(try text("The", in: show(Button { } label: { Text(long).padding(4) }), clipped: true).lines, 1)
        XCTAssertGreaterThan(try text("The", in: show(
            Button { } label: { Text(long).padding(4) }.buttonStyle(.plain))).lines, 1)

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
