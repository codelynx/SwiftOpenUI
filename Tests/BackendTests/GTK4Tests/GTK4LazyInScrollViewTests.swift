import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #558: a lazy stack or grid in a ScrollView is as long as its rows, scrolls
/// with the ScrollView, and builds only the rows on screen. Real windows.
final class GTK4LazyInScrollViewTests: XCTestCase {
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0 || gtk_init_check() != 0, "GTK not available")
        (built, appeared, disappeared, proxy) = ([], [], [], nil)
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.01)
    }

    // MARK: - Size and laziness

    func testFillsTheSpaceAndStaysLazy() {
        let forms: [(String, AnyView, String)] = [
            ("whole content", AnyView(ScrollView { rows(5000) }), "row 0"),
            ("padded", AnyView(ScrollView { rows(5000).padding() }), "row 0"),
            ("below a header", AnyView(ScrollView { VStack { Text("header"); rows(5000); Text("footer") } }), "header"),
            ("view of its own", AnyView(ScrollView { Custom() }), "row 0"),
            ("grid", AnyView(ScrollView { grid(5000) }), "row 0"),
            ("grid below a header", AnyView(ScrollView { VStack { Text("header"); grid(5000) } }), "header"),
        ]
        for (name, view, first) in forms {
            (built, appeared, disappeared) = ([], [], [])
            let window = show(view)
            let shown = visible(in: window)
            // On Wayland the title bar is part of the window's 400.
            let height = Double(gtk_widget_get_height(gtk_window_get_child(window)))
            XCTAssertEqual(shown.first?.text, first, name)
            XCTAssertGreaterThan((shown.last?.y ?? 0) + (shown.last?.height ?? 0), height - 35, "\(name): fills \(height)")
            XCTAssertFalse(shown.contains { $0.text == "footer" }, name)
            XCTAssertLessThan(built.count, 400, "\(name): lazy")
            tearDown()
        }
    }

    func testHorizontal() {
        let forms: [(String, AnyView)] = [
            ("whole content", AnyView(ScrollView(.horizontal) { columns(5000) })),
            ("beside a view", AnyView(ScrollView(.horizontal) { HStack { Text("header"); columns(5000) } })),
            ("grid", AnyView(ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(30)), GridItem(.fixed(30))]) {
                    ForEach(0..<5000, id: \.self) { Row(index: $0) }
                }
            })),
        ]
        for (name, view) in forms {
            built = []
            let shown = visible(in: show(view), horizontally: true)
            XCTAssertGreaterThan((shown.last?.x ?? 0) + (shown.last?.width ?? 0), 250, "\(name): fills 300")
            XCTAssertLessThan(built.count, 400, "\(name): lazy")
            tearDown()
        }
    }

    func testShortListKeepsWhatFollowsCloseBy() {
        let shown = visible(in: show(ScrollView { VStack { rows(3); Text("footer") } }))
        XCTAssertEqual(shown.map(\.text), ["row 0", "row 1", "row 2", "footer"])
        XCTAssertLessThan(shown.last?.y ?? .infinity, 130)
    }

    func testBesideOtherViewsInAFrameAndNested() {
        var shown = visible(in: show(VStack { Text("above"); ScrollView { rows(5000) }; Text("below") }))
        XCTAssertEqual([shown.first?.text, shown.last?.text], ["above", "below"])
        XCTAssertGreaterThan(shown.count, 11)
        shown = visible(in: show(ScrollView { VStack { Text("header"); rows(5000) } }.frame(width: 200, height: 150)))
        XCTAssertTrue((4...7).contains(shown.count), "\(shown.map(\.text))")
        // A lazy stack in a row of another.
        shown = visible(in: show(ScrollView { LazyVStack { Text("header"); rows(8); Text("footer") } }))
        XCTAssertEqual(shown.map(\.text), ["header"] + (0..<8).map { "row \($0)" } + ["footer"])
    }

    func testInASheet() {
        show(SheetHost())
        settleWindows(atLeast: 0.3)
        XCTAssertGreaterThan(appeared.count, 8)
        XCTAssertLessThan(built.count, 400)
    }

    // MARK: - Scrolling

    func testScrollsToTheEndAndBack() {
        for (name, view, last) in [
            ("whole content", AnyView(ScrollView { rows(1000) }), "row 999"),
            ("between views", AnyView(ScrollView { VStack { Text("header"); rows(1000); Text("footer") } }), "footer"),
            ("uneven rows", AnyView(ScrollView { VStack { Text("header"); uneven(1000); Text("footer") } }), "footer"),
            ("grid", AnyView(ScrollView { VStack { grid(1001); Text("footer") } }), "footer"),
            ("rows that wrap", AnyView(ScrollView { VStack { wrapping(1000); Text("footer") } }), "footer"),
        ] {
            (built, appeared, disappeared) = ([], [], [])
            let window = show(view)
            let first = visible(in: window).first?.text
            // The end moves as rows are measured.
            for _ in 0..<5 { scroll(window, to: .infinity) }
            let end = visible(in: window)
            XCTAssertEqual(end.last?.text, last, name)
            XCTAssertTrue(end.contains { $0.text.hasPrefix("row 999") }, "\(name): \(end.map(\.text))")
            assertEvenlySpaced(end, name)
            XCTAssertTrue(disappeared.contains(0), "\(name): row 0 is gone")
            scroll(window, to: 0)
            XCTAssertEqual(visible(in: window).first?.text, first, name)
            tearDown()
        }
    }

    /// In steps, every row comes by, once, in order, without gaps.
    func testScrollsInSteps() {
        let window = show(ScrollView { VStack { Text("header"); rows(300); Text("footer") } })
        var last = -1
        for step in 0..<20 {
            scroll(window, to: Double(step) * 200)
            let shown = visible(in: window).compactMap { Int($0.text.dropFirst(4)) }
            XCTAssertEqual(shown, Array((shown.first ?? 0)...(shown.last ?? 0)), "step \(step)")
            XCTAssertLessThanOrEqual(shown.first ?? .max, last + 1, "step \(step)")
            last = shown.last ?? last
        }
        XCTAssertGreaterThan(last, 100)
    }

    /// Also outside a ScrollView: a click far down the scrollbar, say.
    func testFirstJumpIsFarBelowTheBuiltRows() {
        for (name, view) in [("lazy stack", AnyView(rows(5000))),
                             ("whole content", AnyView(ScrollView { rows(5000) })),
                             ("below a header", AnyView(ScrollView { VStack { Text("header"); rows(5000) } })),
                             ("list", AnyView(List { ForEach(0..<5000, id: \.self) { Row(index: $0) } }))] {
            built = []
            let window = show(view)
            scroll(window, to: 60000)
            XCTAssertGreaterThan(visible(in: window).count, 7, name)
            XCTAssertLessThan(built.count, 800, name)
            tearDown()
        }
    }

    /// Several offsets before one layout, as on a busy machine. GTK alone went
    /// back to the end for some heights of the rows.
    func testSeveralOffsetsBeforeALayout() {
        for height in 14..<46 {
            let cells = LazyVGrid(columns: 2, data: Array(0..<500)) { Text("row \($0)").frame(height: CGFloat(height)) }
            for (name, view) in [("grid", AnyView(ScrollView { cells })),
                                 ("below a header", AnyView(ScrollView { VStack { Text("header"); cells } }))] {
                let window = show(view)
                scroll(window, to: .infinity)
                XCTAssertEqual(visible(in: window).last?.text, "row 499", "\(name), \(height)")
                var offset = offsetOfOutermost(window)
                while offset > 0 {
                    offset = max(0, offset - max(200, offset / 2))
                    setOffset(window, offset)
                }
                settleWindows(atLeast: 0.06)
                XCTAssertEqual(offsetOfOutermost(window), 0, "\(name), \(height)")
                XCTAssertEqual(visible(in: window).first?.text, name == "grid" ? "row 0" : "header", "\(name), \(height)")
                tearDown()
            }
        }
    }

    /// Asked for a row right after being scrolled, it shows that row, and
    /// no other place on the way.
    func testScrollToBeforeTheLayoutOfAScroll() {
        let stack = LazyVStack { ForEach(0..<1000, id: \.self) { Text("row \($0)").frame(height: 30) } }
        let grid = LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
            ForEach(0..<1000, id: \.self) { Text("row \($0)").frame(height: 30) }
        }
        for (name, rows) in [("stack", AnyView(stack)), ("grid", AnyView(grid))] {
            for (place, view) in [("alone", rows), ("below a header", AnyView(VStack { Text("header"); rows }))] {
                for (offsets, row) in [([400.0, 3000], 900), ([9000, 6000], 20), ([.infinity, 0], 500), ([40, 80], 900)] {
                    let name = "\(name) \(place), \(offsets) then \(row)"
                    let window = show(AnyView(ScrollViewReader { p in let _ = proxy = p; ScrollView { view } }))
                    for offset in offsets { setOffset(window, offset) }
                    proxy?.scrollTo(row)
                    painted = []
                    let clock = gpointer(gtk_widget_get_frame_clock(gtk_window_get_child(window)))!
                    let handler = g_signal_connect_data(clock, "paint", unsafeBitCast({ _, data in
                        painted.append(gtk_adjustment_get_value(data!.assumingMemoryBound(to: GtkAdjustment.self)))
                    } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                        gpointer(outermost(window)), nil, GConnectFlags(rawValue: 0))
                    settleWindows(atLeast: 0.15)
                    g_signal_handler_disconnect(clock, handler)
                    XCTAssertTrue(visible(in: window).contains { $0.text == "row \(row)" }, name)
                    let end = offsetOfOutermost(window)
                    XCTAssertGreaterThan(painted.count, 1, name)
                    // `scrollTo` shows from the second frame on, also without a scroll before it.
                    XCTAssertFalse(painted.dropFirst().contains { abs($0 - end) > 400 }, "\(name): \(painted), \(end)")
                    tearDown()
                }
            }
        }
    }

    /// The box of a list is as long as its rows really are.
    func testNoSpaceIsLeftAfterRowsThatWrap() throws {
        for (name, view) in [("stack", AnyView(ScrollView { VStack { wrapping(6); Text("footer") } })),
                             ("grid", AnyView(ScrollView { VStack { grid(6); Text("footer") } }))] {
            let shown = visible(in: show(view, height: 700))
            let (last, footer) = (try XCTUnwrap(shown.dropLast().last), try XCTUnwrap(shown.last))
            XCTAssertEqual(footer.text, "footer", name)
            XCTAssertLessThan(footer.y - last.y - last.height, 20, name)
            tearDown()
        }
    }

    func testScrollTo() {
        for (name, view) in [
            ("whole content", AnyView(ScrollViewReader { p in let _ = proxy = p; ScrollView { rows(5000) } })),
            ("below a header", AnyView(ScrollViewReader { p in
                let _ = proxy = p
                ScrollView { VStack { Text("header"); rows(5000); Text("footer") } }
            })),
        ] {
            let window = show(view)
            for target in [4000, 10, 4999, 0] {
                proxy?.scrollTo(target)
                settleWindows(atLeast: 0.2)
                let row = visible(in: window).first { $0.text == "row \(target)" }
                XCTAssertNotNil(row, "\(name): \(target)")
                XCTAssertGreaterThanOrEqual(row?.y ?? -1, -1, "\(name): \(target)")
                XCTAssertLessThanOrEqual((row?.y ?? 999) + (row?.height ?? 0), 401, "\(name): \(target)")
            }
            tearDown()
        }
    }

    func testPositionIsKeptWhenAViewAroundIsRebuilt() {
        for header in [false, true] {
            let model = Model()
            let window = show(Rebuilt(model: model, header: header))
            scroll(window, to: 3000)
            let before = visible(in: window).map(\.text)
            model.count += 1
            settleWindows(atLeast: 0.3)
            let after = visible(in: window).map(\.text)
            XCTAssertEqual([before.first, after.first], ["count 0", "count 1"])
            // The offset is the same; what GTK estimates for the rows above
            // isn't quite.
            let rows = [before, after].map { Int($0[1].dropFirst(4)) ?? -9 }
            XCTAssertEqual(rows[1], rows[0], accuracy: 1, "header \(header)")
            XCTAssertGreaterThan(rows[1], 90)
            tearDown()
        }
    }

    // MARK: - Pages of a NavigationStack, and rows

    /// A page isn't scrolled by the List or ScrollView its link is in.
    func testInAPagePushedFromScrolledContent() {
        let link = NavigationLink("open") { rows(500) }
        let below = NavigationLink("open") { VStack { Text("header"); rows(500) } }
        let value = NavigationLink("open", value: 1)
        let forms: [(String, AnyView, String)] = [
            ("link in a list", AnyView(NavigationStack { List { link } }), "row 0"),
            ("link in a long list", AnyView(NavigationStack {
                List { ForEach(0..<1000, id: \.self) { _ in link } }
            }), "row 0"),
            ("link in a scroll view", AnyView(NavigationStack { ScrollView { link } }), "row 0"),
            ("link in a lazy stack", AnyView(NavigationStack { ScrollView { LazyVStack { link } } }), "row 0"),
            ("page with a header", AnyView(NavigationStack { List { below } }), "header"),
            ("destination in a list", AnyView(NavigationStack {
                List { value.navigationDestination(for: Int.self) { _ in rows(500) } }
            }), "row 0"),
            ("destination in a scroll view", AnyView(NavigationStack {
                ScrollView { value.navigationDestination(for: Int.self) { _ in VStack { Text("header"); rows(500) } } }
            }), "header"),
            ("stack in a scroll view", AnyView(ScrollView {
                NavigationStack { link }.frame(height: 390)
            }), "row 0"),
        ]
        for (name, view, first) in forms {
            built = []
            let window = show(view)
            click("open", in: window)
            settleWindows(atLeast: 0.4)
            assertFilled(window, first: first, name)
            XCTAssertLessThan(built.count, 400, "\(name): lazy")
            tearDown()
        }
    }

    /// The root page has its own scrolling too.
    func testInTheRootPageOfAStackInAScrollView() {
        let window = show(ScrollView { NavigationStack { rows(500) }.frame(height: 390) })
        assertFilled(window, first: "row 0", "root")
        XCTAssertLessThan(built.count, 400)
    }

    /// What only the place of the stack or link asks for ends at the page.
    func testAPageStartsAnew() {
        var seen: EnvironmentValues?
        _ = gtkScrolled(along: [.vertical, .horizontal], listIsContent: true) {
            gtkWithTextOnOneLine {
                gtkRenderView(NavigationStack { SeesEnvironment { seen = $0 } })
            }
        }
        XCTAssertEqual(seen?.gtkScrollAxes, [])
        XCTAssertEqual(seen?.gtkListIsScrollViewsContent, false)
        XCTAssertEqual(seen?.gtkTextStaysOnOneLine, false)
    }

    /// A rebuild of the host pushes the pages again.
    func testInAPagePushedAgainOnARebuild() {
        for path in [false, true] {
            let model = Model()
            let window = show(Pushed(model: model, byPath: path))
            click("open", in: window)
            settleWindows(atLeast: 0.4)
            assertFilled(window, first: "count 0", "path \(path)")
            model.count += 1
            settleWindows(atLeast: 0.4)
            assertFilled(window, first: "count 1", "path \(path), again")
            tearDown()
        }
    }

    /// A box that finds no ScrollView shows its list.
    func testShowsTheListWithoutAScrolledWindow() {
        let shown = visible(in: show(gtkScrolled(along: .vertical) { gtkRenderView(rows(5)) }))
        XCTAssertEqual(shown.map(\.text), (0..<5).map { "row \($0)" })
    }

    /// In a List that builds all its rows, one that doesn't, and a lazy stack.
    func testInARow() {
        let forms: [(String, (Int) -> AnyView)] = [
            ("list", { count in AnyView(List { rows(8); ForEach(0..<count, id: \.self) { Text("after \($0)") } }) }),
            ("lazy stack", { count in
                AnyView(LazyVStack { rows(8); ForEach(0..<count, id: \.self) { Text("after \($0)") } })
            }),
        ]
        for (name, view) in forms {
            for count in [20, 1000] {
                let window = show(view(count))
                XCTAssertEqual(visible(in: window).prefix(9).map(\.text), (0..<8).map { "row \($0)" } + ["after 0"],
                               "\(name), \(count)")
                scroll(window, to: 100)
                assertEvenlySpaced(visible(in: window).filter { $0.text.hasPrefix("row") }, "\(name), \(count)")
                scroll(window, to: 0)
                XCTAssertEqual(visible(in: window).first?.text, "row 0", "\(name), \(count)")
                tearDown()
            }
        }
    }

    // MARK: - Helpers

    private func assertFilled(_ window: UnsafeMutablePointer<GtkWindow>, first: String, _ name: String,
                              line: UInt = #line) {
        let shown = visible(in: window)
        XCTAssertEqual(shown.first?.text, first, name, line: line)
        let height = Double(gtk_widget_get_height(gtk_window_get_child(window)))
        XCTAssertGreaterThan((shown.last?.y ?? 0) + (shown.last?.height ?? 0), height - 45, "\(name): fills \(height)",
                             line: line)
    }

    private func click(_ title: String, in window: UnsafeMutablePointer<GtkWindow>) {
        func find(_ widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
            if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkButton",
               let label = gtk_button_get_label(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkButton.self)),
               String(cString: label) == title { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
        guard let button = find(gtk_window_get_child(window)!) else { return XCTFail("no button \(title)") }
        var value = GValue()
        g_value_init(&value, gtk_button_get_type())
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", gtk_button_get_type()), 0, nil)
        g_value_unset(&value)
    }

    /// Scroll the window's outermost ScrollView.
    private func scroll(_ window: UnsafeMutablePointer<GtkWindow>, to offset: Double) {
        setOffset(window, offset)
        settleWindows(atLeast: 0.06)
    }

    private func setOffset(_ window: UnsafeMutablePointer<GtkWindow>, _ offset: Double) {
        let adjustment = outermost(window)
        gtk_adjustment_set_value(adjustment, min(offset, gtk_adjustment_get_upper(adjustment)))
    }

    private func offsetOfOutermost(_ window: UnsafeMutablePointer<GtkWindow>) -> Double {
        gtk_adjustment_get_value(outermost(window))
    }

    private func outermost(_ window: UnsafeMutablePointer<GtkWindow>) -> UnsafeMutablePointer<GtkAdjustment> {
        func find(_ widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
            if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkScrolledWindow" { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
        return gtk_scrolled_window_get_vadjustment(OpaquePointer(find(gtk_window_get_child(window)!)!))!
    }

    /// No row on another, and none missing between two.
    private func assertEvenlySpaced(_ shown: [Shown], _ name: String, line: UInt = #line) {
        let rows = shown.compactMap { $0.text.split(separator: " ").dropFirst().first.flatMap { Int($0) } }
        XCTAssertEqual(rows, Array((rows.first ?? 0)...(rows.last ?? 0)), name, line: line)
        for (a, b) in zip(shown, shown.dropFirst()) where b.y != a.y {
            XCTAssertGreaterThanOrEqual(b.y, a.y + a.height - 0.5, "\(name): \(a.text), \(b.text)", line: line)
        }
    }

    @discardableResult
    private func show(_ view: some View, width: Int = 300, height: Int = 400) -> UnsafeMutablePointer<GtkWindow> {
        show(gtkRenderView(view), width: width, height: height)
    }

    @discardableResult
    private func show(_ content: OpaquePointer, width: Int = 300, height: Int = 400) -> UnsafeMutablePointer<GtkWindow> {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        // As an app's window has it, before it is on screen.
        if let bar = findTitlebar(in: widgetFromOpaque(content)) { gtk_window_set_titlebar(window, bar) }
        gtk_window_set_child(window, gtkRootContentContainer(widgetFromOpaque(content)))
        gtk_window_set_default_size(window, gint(width), gint(height))
        gtk_window_present(window)
        settleWindows(atLeast: 0.1)
        return window
    }

    private struct Shown { var text: String; var x, y, width, height: Double }

    /// The texts in view, from the top, or from the left.
    private func visible(in window: UnsafeMutablePointer<GtkWindow>, horizontally: Bool = false) -> [Shown] {
        let root = gtk_window_get_child(window)!
        var found: [Shown] = []
        func visit(_ widget: UnsafeMutablePointer<GtkWidget>, _ clip: (Double, Double, Double, Double)) {
            guard gtk_widget_get_mapped(widget) != 0 else { return }
            var origin = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
            guard gtk_widget_compute_point(widget, root, &origin, &point) != 0 else { return }
            let frame = (Double(point.x), Double(point.y), Double(point.x) + Double(gtk_widget_get_width(widget)),
                         Double(point.y) + Double(gtk_widget_get_height(widget)))
            let part = (max(clip.0, frame.0), max(clip.1, frame.1), min(clip.2, frame.2), min(clip.3, frame.3))
            if gtk_swift_is_label(widget) != 0 {
                if part.2 > part.0, part.3 > part.1 {
                    found.append(Shown(text: String(cString: gtk_label_get_text(OpaquePointer(widget))),
                                       x: frame.0, y: frame.1, width: frame.2 - frame.0, height: frame.3 - frame.1))
                }
                return
            }
            let clips = gtk_widget_get_overflow(widget) == GTK_OVERFLOW_HIDDEN
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                visit(current, clips ? part : clip)
                child = gtk_widget_get_next_sibling(current)
            }
        }
        visit(root, (0, 0, Double(gtk_widget_get_width(root)), Double(gtk_widget_get_height(root))))
        return found.sorted { horizontally ? $0.x < $1.x : ($0.y, $0.x) < ($1.y, $1.x) }
    }
}

// MARK: - Fixtures

nonisolated(unsafe) private var built: Set<Int> = []
nonisolated(unsafe) private var appeared: [Int] = []
nonisolated(unsafe) private var disappeared: [Int] = []
nonisolated(unsafe) private var proxy: ScrollViewProxy?
nonisolated(unsafe) private var painted: [Double] = []

private func rows(_ count: Int) -> some View { LazyVStack { ForEach(0..<count, id: \.self) { Row(index: $0) } } }

private func columns(_ count: Int) -> some View {
    LazyHStack { ForEach(0..<count, id: \.self) { Row(index: $0) } }
}

private func uneven(_ count: Int) -> some View {
    LazyVStack { ForEach(0..<count, id: \.self) { Row(index: $0).frame(height: CGFloat(20 + $0 % 7 * 15)) } }
}

private func wrapping(_ count: Int) -> some View {
    LazyVStack {
        ForEach(0..<count, id: \.self) { index in
            Text("row \(index) " + String(repeating: "is a long one ", count: 1 + index % 5 * 2))
                .onDisappear { disappeared.append(index) }
        }
    }
}

private func grid(_ count: Int) -> some View {
    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
        ForEach(0..<count, id: \.self) { Row(index: $0) }
    }
}

private struct Row: View {
    let index: Int
    var body: some View {
        let _ = built.insert(index)
        Text("row \(index)").onAppear { appeared.append(index) }.onDisappear { disappeared.append(index) }
    }
}

private struct Custom: View {
    var body: some View { LazyVStack { ForEach(0..<5000, id: \.self) { Row(index: $0) } } }
}

private struct SheetHost: View {
    @State private var shown = true
    var body: some View {
        Text("under").sheet(isPresented: $shown) {
            ScrollView { VStack { Text("header"); Custom() } }.frame(width: 300, height: 400)
        }
    }
}

private final class Model: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var count = 0
}

private struct Rebuilt: View {
    @ObservedObject var model: Model
    let header: Bool
    var body: some View {
        VStack {
            Text("count \(model.count)")
            if header {
                ScrollView { VStack { Text("header"); Custom() } }
            } else {
                ScrollView { LazyVStack { ForEach(0..<5000, id: \.self) { Row(index: $0) } } }
            }
        }
    }
}

/// A List with a link to a page with a lazy stack, in a stack with or without a path.
private struct Pushed: View {
    @ObservedObject var model: Model
    let byPath: Bool
    @State private var path = NavigationPath()

    var body: some View {
        let count = model.count
        if byPath {
            NavigationStack(path: $path) {
                List {
                    NavigationLink("open", value: 1)
                        .navigationDestination(for: Int.self) { _ in VStack { Text("count \(count)"); rows(500) } }
                }
            }
        } else {
            NavigationStack {
                List { NavigationLink("open") { VStack { Text("count \(model.count)"); rows(500) } } }
            }
        }
    }
}

private struct SeesEnvironment: View {
    let see: (EnvironmentValues) -> Void
    var body: some View {
        let _ = see(getCurrentEnvironment())
        Text("page")
    }
}
