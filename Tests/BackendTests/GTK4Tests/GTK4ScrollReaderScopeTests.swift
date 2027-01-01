import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #599: a ScrollViewProxy reaches only its own reader's content, as in
/// SwiftUI: readers nested in it included, the first match winning, never a
/// view outside it, or in a sheet or popover opened from it.
final class GTK4ScrollReaderScopeTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0 || gtk_init_check() != 0, "GTK not available")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    // MARK: - 1. Readers side by side

    func testSideBySideReadersScrollTheirOwnList() throws {
        let probe = Probe()
        show(HStack {
            Reader("L", probe) { Rows("L") }
            Reader("R", probe) { Rows("R") }
        })
        try scroll(probe["L"], to: 50)
        XCTAssertTrue(try isShown("L 50")); XCTAssertEqual(try offset("R"), 0)
        let left = try offset("L")
        try scroll(probe["R"], to: 70)
        XCTAssertTrue(try isShown("R 70")); XCTAssertEqual(try offset("L"), left)
    }

    // MARK: - 2. Nested, outside, in a sheet, twice

    func testNestedReaders() throws {
        let probe = Probe()
        show(Reader("outer", probe) {
            VStack {
                Rows("out", from: 1000)
                Reader("inner", probe) { Rows("in") }
            }
        })
        try scroll(probe["outer"], to: 40)
        XCTAssertTrue(try isShown("in 40"))
        let inner = try offset("in")
        try scroll(probe["inner"], to: 1050)
        XCTAssertEqual(try offset("out", from: 1000), 0, "the inner proxy reached the outer content")
        XCTAssertEqual(try offset("in"), inner)
        try scroll(probe["outer"], to: 1050)
        XCTAssertTrue(try isShown("out 1050"))
    }

    func testAnIDOutsideTheReader() throws {
        let probe = Probe()
        show(HStack { Reader("mine", probe) { Rows("mine", count: 10) }; Rows("other") })
        try scroll(probe["mine"], to: 50)
        XCTAssertEqual(try offset("other"), 0)
    }

    func testAnIDInASheetOrPopover() throws {
        for kind in ["sheet", "popover"] {
            let probe = Probe()
            show(Reader("mine", probe) { Presenter(kind: kind) })
            settleWindows(atLeast: 0.4)
            try scroll(probe["mine"], to: 50)
            XCTAssertEqual(try offset("up"), 0, kind)
            // The content's own proxy does reach it.
            try scroll(XCTUnwrap(Presenter.inside), to: 50)
            XCTAssertTrue(try isShown("up 50"), kind)
            tearDown()
        }
    }

    func testTheFirstMatchWins() throws {
        let probe = Probe()
        show(Reader("both", probe) { HStack { Rows("first"); Rows("second") } })
        try scroll(probe["both"], to: 50)
        XCTAssertTrue(try isShown("first 50")); XCTAssertEqual(try offset("second"), 0)
        tearDown()

        // Also with a lazy stack after it, or before it.
        show(Reader("both", probe) { HStack { Rows("first"); LazyRows("second") } })
        try scroll(probe["both"], to: 50)
        XCTAssertTrue(try isShown("first 50")); XCTAssertEqual(try offset("second"), 0)
        tearDown()
        show(Reader("both", probe) { HStack { LazyRows("first"); Rows("second") } })
        try scroll(probe["both"], to: 50)
        XCTAssertTrue(try isShown("first 50")); XCTAssertEqual(try offset("second"), 0)
    }

    // MARK: - 3. Nowhere

    func testAnIDThatIsNowhere() throws {
        let probe = Probe()
        show(Reader("mine", probe) { Rows("mine") })
        try scroll(probe["mine"], to: "nowhere")
        XCTAssertEqual(try offset("mine"), 0)
        try scroll(probe["mine"], to: 50)
        let before = try offset("mine")
        try scroll(probe["mine"], to: 5000)
        XCTAssertEqual(try offset("mine"), before)
    }

    // MARK: - 4. After a rebuild

    func testAProxyKeptFromBeforeARebuild() throws {
        for lazy in [false, true] {
            let probe = Probe()
            show(Generations(probe: probe, lazy: lazy))
            let kept = try XCTUnwrap(probe["it"])
            for generation in 1...2 {
                try XCTUnwrap(probe.generation).wrappedValue = generation
                settleWindows(atLeast: 0.2)
                try scroll(kept, to: 60 + generation)
                XCTAssertTrue(try isShown("g\(generation) \(60 + generation)"), "lazy: \(lazy)")
            }
            tearDown()
        }
    }

    /// An id goes with its view, and changes with it.
    func testIDsThatChange() throws {
        let probe = Probe()
        show(Reader("it", probe) { Changing(probe: probe) })
        try scroll(probe["it"], to: 60)
        XCTAssertTrue(try isShown("row 60"))
        try XCTUnwrap(probe.generation).wrappedValue = 100
        settleWindows(atLeast: 0.2)
        let before = try offset("row", from: 100)
        try scroll(probe["it"], to: 60)
        XCTAssertEqual(try offset("row", from: 100), before, "row 60 is gone")
        try scroll(probe["it"], to: 199)
        XCTAssertTrue(try isShown("row 199"))
        try scroll(probe["it"], to: 100)
        XCTAssertTrue(try isShown("row 100"))
    }

    // MARK: - 5. Rows of a ForEach without `.id()`

    func testRowsOfAForEach() throws {
        func rows(_ count: Int = 100) -> some View {
            ForEach(0..<count, id: \.self) { Text("row \($0)").frame(height: 30) }
        }
        for (name, view) in [
            ("a stack", AnyView(ScrollView { VStack { rows() } })),
            ("beside other views", AnyView(ScrollView { VStack { Text("top"); rows(); Text("end") } })),
            ("alone", AnyView(ScrollView { rows() })),
            ("in a Group", AnyView(ScrollView { VStack { Group { if true { rows() } } } })),
            ("bordered", AnyView(ScrollView { VStack { rows().border(.red) } })),
            ("two views each", AnyView(ScrollView { VStack {
                ForEach(0..<100, id: \.self) { Text("row \($0)").frame(height: 30); Text("more") }
            } })),
            ("an if in each", AnyView(ScrollView { VStack {
                ForEach(0..<100, id: \.self) { i in if i >= 0 { Text("row \(i)").frame(height: 30) } }
            } })),
            ("an HStack in each", AnyView(ScrollView { VStack {
                ForEach(0..<100, id: \.self) { i in HStack { Text("row \(i)").frame(height: 30); Text("more") } }
            } })),
            ("grid rows", AnyView(ScrollView { Grid {
                ForEach(0..<100, id: \.self) { i in GridRow { Text("row \(i)").frame(height: 30); Text("more") } }
            } })),
            ("a List", AnyView(List { rows() })),
            ("a long List", AnyView(List { rows(600) })),
        ] {
            let probe = Probe()
            show(Reader("it", probe) { view })
            XCTAssertFalse(try isShown("row 80", orMissing: true), name)
            for row in [80, 99, 0, 40] {
                try scroll(probe["it"], to: row)
                XCTAssertTrue(try isShown("row \(row)", orMissing: true), "\(name): \(row)")
            }
            tearDown()
        }
    }

    /// Asked for the same row again after the user scrolled away.
    func testTheSameRowAgain() throws {
        let probe = Probe()
        show(Reader("it", probe) { Rows("it") })
        for _ in 0..<2 {
            try scroll(probe["it"], to: 50)
            XCTAssertTrue(try isShown("it 50"))
            gtk_adjustment_set_value(try adjustment("it", from: 0), 0)
            settleWindows(atLeast: 0.1)
            XCTAssertFalse(try isShown("it 50"))
        }
    }

    /// The keyboard focus stays where it is.
    func testKeepsTheFocus() throws {
        let probe = Probe()
        show(VStack { TextField("name", text: .constant("")); Reader("it", probe) { Rows("it") } })
        let window = try XCTUnwrap(windows.last)
        let before = gtk_window_get_focus(window)
        XCTAssertNotNil(before)
        try scroll(probe["it"], to: 50)
        XCTAssertTrue(try isShown("it 50"))
        XCTAssertEqual(gtk_window_get_focus(window), before)
    }

    /// A chat: a row is added, and scrolled to at once.
    func testScrollsToARowJustAdded() throws {
        for lazy in [false, true] {
            let probe = Probe()
            show(Growing(probe: probe, lazy: lazy))
            for count in [51, 52, 60] {
                try XCTUnwrap(probe.generation).wrappedValue = count
                settleWindows(atLeast: 0.5)
                XCTAssertTrue(try isShown("row \(count - 1)", orMissing: true), "lazy: \(lazy), \(count)")
            }
            tearDown()
        }
    }

    /// A view with an `.id()` of its own in a built row of a lazy stack.
    func testAnIDInALazyRow() throws {
        let probe = Probe()
        show(Reader("it", probe) {
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(0..<100, id: \.self) { Text("row \($0)").frame(height: 30).id("own \($0)") } }
            }.frame(height: 150)
        })
        XCTAssertFalse(try isShown("row 10", orMissing: true))
        try scroll(probe["it"], to: "own 10")
        XCTAssertTrue(try isShown("row 10", orMissing: true))
    }

    /// The old offset can't be put back, and isn't waited for.
    func testContentThatGotShorter() throws {
        for lazy in [false, true] {
            let probe = Probe()
            show(Growing(probe: probe, lazy: lazy, target: { _ in 15 }))
            try scroll(probe["it"], to: 45)
            try XCTUnwrap(probe.generation).wrappedValue = 30
            settleWindows(atLeast: 0.45)
            XCTAssertTrue(try isShown("row 15", orMissing: true), "lazy: \(lazy)")
            // No late scroll undoes the user's.
            gtk_adjustment_set_value(try adjustment("row", from: 0), 0)
            settleWindows(atLeast: 1.2)
            XCTAssertFalse(try isShown("row 15", orMissing: true), "lazy: \(lazy)")
            tearDown()
        }
    }

    /// Rebuilt again before the row it was asked for was laid out.
    func testAnotherRebuildBeforeItScrolls() throws {
        for lazy in [false, true] { try assertScrolls(lazy: lazy, rebuiltAfter: 0) }
    }

    /// Or while it scrolls: a lazy container does so in its next layout.
    func testAnotherRebuildWhileItScrolls() throws {
        for lazy in [false, true] {
            for delay in [0, 0.004, 0.008, 0.012, 0.02, 0.03, 0.045, 0.06] {
                try assertScrolls(lazy: lazy, rebuiltAfter: delay, busyFor: 0.02)
            }
        }
    }

    private func assertScrolls(lazy: Bool, rebuiltAfter delay: TimeInterval, busyFor busy: TimeInterval = 0) throws {
        let probe = Probe()
        show(Growing(probe: probe, lazy: lazy))
        try XCTUnwrap(probe.generation).wrappedValue = 70
        while probe.built != 70 { g_main_context_iteration(nil, 0) }
        // Not `settleWindows`, which waits for frames too.
        let end = Date().addingTimeInterval(delay)
        while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(200) } }
        // On a busy machine the next frame comes later than the rebuild.
        usleep(UInt32(busy * 1_000_000))
        try XCTUnwrap(probe.other).wrappedValue += 1
        settleWindows(atLeast: 0.3)
        let limit = Date().addingTimeInterval(5)
        while try !isShown("row 69", orMissing: true), Date() < limit { settleWindows(atLeast: 0.05) }
        settleWindows(atLeast: 0.1)
        XCTAssertTrue(try isShown("row 69", orMissing: true),
                      "lazy: \(lazy), after \(delay), at \((try? offset("row")) ?? -1)")
        tearDown()
    }

    func testTheLastOfSeveralRequestsWins() throws {
        for lazy in [false, true] {
            let probe = Probe()
            show(Reader("it", probe) { if lazy { LazyRows("it") } else { Rows("it") } })
            for (first, last) in [(10, 90), (90, 10), (40, 60)] {
                probe["it"]?.scrollTo(first)
                try scroll(probe["it"], to: last)
                XCTAssertTrue(try isShown("it \(last)", orMissing: true), "lazy: \(lazy), \(first) then \(last)")
            }
            tearDown()
        }
    }

    /// As from a slider: a request each frame, and the list keeps up.
    func testManyRequestsDoNotPileUp() throws {
        let probe = Probe()
        show(Reader("it", probe) { LazyRows("it") })
        let clock = try XCTUnwrap(gtk_widget_get_frame_clock(try scrolledWindow(XCTUnwrap(label("it 0")))))
        func frame() -> gint64 { gdk_frame_clock_get_frame_counter(clock) }
        for row in 1...20 {
            probe["it"]?.scrollTo(row * 4)
            let now = frame(), limit = Date().addingTimeInterval(1)
            while frame() == now, Date() < limit { if g_main_context_iteration(nil, 0) == 0 { usleep(200) } }
        }
        let last = frame(), limit = Date().addingTimeInterval(5)
        while try !isShown("it 80", orMissing: true), Date() < limit { if g_main_context_iteration(nil, 0) == 0 { usleep(200) } }
        XCTAssertTrue(try isShown("it 80", orMissing: true))
        XCTAssertLessThan(frame() - last, 8)
    }

    /// ViewThatFits builds each candidate, and shows the second here.
    func testTheShownPageComesFirst() throws {
        let probe = Probe()
        let long = String(repeating: "too long to fit ", count: 20)
        show(Reader("it", probe) { ViewThatFits { VStack { Text(long); Rows("hidden") }; Rows("shown") } })
        XCTAssertEqual(gtk_widget_get_mapped(try XCTUnwrap(label("hidden 0"))), 0)
        try scroll(probe["it"], to: 50)
        XCTAssertTrue(try isShown("shown 50"))
        tearDown()

        // Also right after a rebuild.
        show(Fitting(probe: probe))
        try XCTUnwrap(probe.generation).wrappedValue = 70
        settleWindows(atLeast: 0.4)
        XCTAssertTrue(try isShown("shown 70"))
    }

    /// Only the innermost one moves, also if the target stays out of view (#703).
    func testScrollViewsInScrollViews() throws {
        let probe = Probe()
        show(Reader("it", probe) {
            ScrollView { VStack(spacing: 0) {
                Color.blue.frame(width: 50, height: 600)
                Rows("in")
                Color.red.frame(width: 50, height: 3000)
            } }
        })
        try scroll(probe["it"], to: 50)
        XCTAssertTrue(try isShown("in 50"))
        XCTAssertEqual(gtk_adjustment_get_value(try outerAdjustment(of: "in 50")), 0)
        tearDown()

        // An inner one taller than the outer, whose target is already in view.
        show(Reader("it", probe) {
            ScrollView { VStack(spacing: 0) {
                Color.blue.frame(width: 50, height: 100)
                ScrollView { VStack(spacing: 0) { ForEach(0..<100, id: \.self) { Text("tall \($0)").frame(height: 30) } } }
                    .frame(height: 600)
                Color.red.frame(width: 50, height: 3000)
            } }
        })
        try scroll(probe["it"], to: 2)
        XCTAssertEqual(gtk_adjustment_get_value(try outerAdjustment(of: "tall 2")), 0)
        try scroll(probe["it"], to: 50)
        XCTAssertTrue(try isShown("tall 50"))
        XCTAssertEqual(gtk_adjustment_get_value(try outerAdjustment(of: "tall 50")), 0)
        tearDown()

        // Down in across in down.
        show(Reader("it", probe) {
            ScrollView { VStack(spacing: 0) {
                Color.blue.frame(width: 50, height: 500)
                ScrollView(.horizontal) { HStack(spacing: 0) { Color.green.frame(width: 700, height: 50); Rows("deep") } }
                Color.red.frame(width: 50, height: 3000)
            } }
        })
        try scroll(probe["it"], to: 50)
        XCTAssertTrue(try isShown("deep 50"))
        XCTAssertFalse(try isInWindow("deep 50"))
        tearDown()

        // Across in down.
        show(Reader("it", probe) {
            ScrollView { VStack(spacing: 0) { ForEach(0..<30, id: \.self) { line in
                ScrollView(.horizontal) { HStack(spacing: 0) { ForEach(0..<30, id: \.self) {
                    Text("cell \(line) \($0)").frame(width: 100, height: 60).id("\(line) \($0)")
                } } }
            } } }
        })
        try scroll(probe["it"], to: "20 25")
        XCTAssertEqual(gtk_adjustment_get_value(try outerAdjustment(of: "cell 20 25")), 0)
        let row = try scrolledWindow(XCTUnwrap(label("cell 20 25")))
        XCTAssertGreaterThan(gtk_adjustment_get_value(gtk_scrolled_window_get_hadjustment(OpaquePointer(row))), 1000)
    }

    /// The content's padding and border count.
    func testPaddedContent() throws {
        func rows() -> some View { ForEach(0..<100, id: \.self) { Text("row \($0)").frame(height: 30) } }
        for (name, view) in [("a Form", AnyView(ScrollView { Form { rows() } })),
                             ("a border", AnyView(ScrollView { VStack { rows() }.border(.red, width: 20) })),
                             ("padding", AnyView(ScrollView { VStack { rows() }.padding(20) }))] {
            let probe = Probe()
            show(Reader("it", probe) { view })
            for row in [50, 80, 20] {
                try scroll(probe["it"], to: row)
                XCTAssertTrue(try isShown("row \(row)"), "\(name): \(row)")
            }
            tearDown()
        }
    }

    /// Before the first of several rebuilds was laid out.
    func testSeveralRebuildsBeforeItScrolls() throws {
        for lazy in [false, true] {
            let probe = Probe()
            show(Growing(probe: probe, lazy: lazy))
            try scroll(probe["it"], to: 30)
            for count in 61...75 {
                try XCTUnwrap(probe.generation).wrappedValue = count
                while probe.built != count { g_main_context_iteration(nil, 0) }
            }
            settleWindows(atLeast: 0.5)
            XCTAssertTrue(try isShown("row 74", orMissing: true), "lazy: \(lazy)")
            tearDown()
        }
    }

    /// As at the end of a chat.
    func testAnEmptyViewAtTheEnd() throws {
        for (name, end) in [("EmptyView", AnyView(EmptyView().id("end"))), ("Text", AnyView(Text("").id("end")))] {
            let probe = Probe()
            show(Reader("it", probe) { ScrollView { VStack(spacing: 0) {
                ForEach(0..<100, id: \.self) { Text("row \($0)").frame(height: 30) }
                end
            } } })
            try scroll(probe["it"], to: "end")
            XCTAssertTrue(try isShown("row 99"), name)
            tearDown()
        }
    }

    /// By the id of either `ForEach`, in a short or long List.
    func testRowsOfNestedForEachesInAList() throws {
        for sections in [10, 40] {
            let probe = Probe()
            show(Reader("it", probe) { List {
                ForEach((0..<sections).map { "s\($0)" }, id: \.self) { section in
                    ForEach(0..<10, id: \.self) { Text("\(section) \($0)").frame(height: 30) }
                }
            } })
            try scroll(probe["it"], to: "s8")
            XCTAssertTrue(try isShown("s8 0", orMissing: true), "\(sections)")
            tearDown()
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_child(window, gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))))
        gtk_window_set_default_size(window, 500, 400)
        gtk_window_present(window)
        settleWindows(atLeast: 0.15)
    }

    private func scroll(_ proxy: ScrollViewProxy?, to id: some Hashable) throws {
        try XCTUnwrap(proxy).scrollTo(id)
        // GTK scrolls there in an animation.
        settleWindows(atLeast: 0.35)
    }

    private func label(_ text: String) -> Widget? {
        func find(_ widget: Widget) -> Widget? {
            if gtk_swift_is_label(widget) != 0 {
                if String(cString: gtk_label_get_text(OpaquePointer(widget))) == text { return widget }
            }
            // Also in a label: the popover pointing to it.
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
        let all = gtk_window_list_toplevels()
        defer { g_list_free(all) }
        var node = all
        while let current = node {
            if let found = find(current.pointee.data.assumingMemoryBound(to: GtkWidget.self)) { return found }
            node = current.pointee.next
        }
        return nil
    }

    private func scrolledWindow(_ label: Widget) throws -> Widget {
        try XCTUnwrap(gtk_widget_get_ancestor(label, gtk_scrolled_window_get_type()), "not in a scrolled window")
    }

    /// Whether the text is wholly in view in its scrolled window.
    private func isShown(_ text: String, orMissing: Bool = false) throws -> Bool {
        guard let label = label(text) else {
            if !orMissing { XCTFail("no \(text)") }
            return false
        }
        let scrolled = try scrolledWindow(label)
        var origin = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
        guard gtk_widget_get_mapped(label) != 0,
              gtk_widget_compute_point(label, scrolled, &origin, &point) != 0 else { return false }
        return point.y >= -1 && point.y + Float(gtk_widget_get_height(label)) <= Float(gtk_widget_get_height(scrolled)) + 1
    }

    /// Whether the text's place is in the window, by every scroll view around it.
    private func isInWindow(_ text: String) throws -> Bool {
        let label = try XCTUnwrap(label(text), "no \(text)"), root = try XCTUnwrap(gtk_window_get_child(try XCTUnwrap(windows.last)))
        var origin = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
        guard gtk_widget_compute_point(label, root, &origin, &point) != 0 else { return false }
        return point.x >= -1 && point.x + Float(gtk_widget_get_width(label)) <= Float(gtk_widget_get_width(root)) + 1
            && point.y >= -1 && point.y + Float(gtk_widget_get_height(label)) <= Float(gtk_widget_get_height(root)) + 1
    }

    private func outerAdjustment(of text: String) throws -> UnsafeMutablePointer<GtkAdjustment> {
        let inner = try scrolledWindow(XCTUnwrap(label(text)))
        return gtk_scrolled_window_get_vadjustment(OpaquePointer(try scrolledWindow(XCTUnwrap(gtk_widget_get_parent(inner)))))
    }

    private func adjustment(_ prefix: String, from: Int) throws -> UnsafeMutablePointer<GtkAdjustment> {
        // A lazy stack may not have its first row built.
        let label = try XCTUnwrap((from..<(from + 100)).lazy.compactMap { self.label("\(prefix) \($0)") }.first, "no \(prefix)")
        return gtk_scrolled_window_get_vadjustment(OpaquePointer(try scrolledWindow(label)))
    }

    private func offset(_ prefix: String, from: Int = 0) throws -> Double {
        gtk_adjustment_get_value(try adjustment(prefix, from: from))
    }
}

private final class Probe {
    var proxies: [String: ScrollViewProxy] = [:]
    var generation: Binding<Int>?
    var other: Binding<Int>?
    var built = 0
    subscript(name: String) -> ScrollViewProxy? { proxies[name] }
}

private struct Reader<Content: View>: View {
    let name: String
    let probe: Probe
    let content: () -> Content
    init(_ name: String, _ probe: Probe, @ViewBuilder content: @escaping () -> Content) {
        (self.name, self.probe, self.content) = (name, probe, content)
    }
    var body: some View {
        ScrollViewReader { proxy in
            let _ = probe.proxies[name] = proxy
            content()
        }
    }
}

/// Texts "<prefix> <i>", each with `.id(i)`.
private struct Rows: View {
    let prefix: String, from: Int, count: Int
    init(_ prefix: String, from: Int = 0, count: Int = 100) { (self.prefix, self.from, self.count) = (prefix, from, count) }
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(from..<(from + count), id: \.self) { Text("\(prefix) \($0)").frame(height: 30).id($0) }
            }
        }
        .frame(height: 150)
    }
}

private struct LazyRows: View {
    let prefix: String
    init(_ prefix: String) { self.prefix = prefix }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) { ForEach(0..<100, id: \.self) { Text("\(prefix) \($0)").frame(height: 30) } }
        }
        .frame(height: 150)
    }
}

private struct Presenter: View {
    nonisolated(unsafe) static var inside: ScrollViewProxy?
    let kind: String
    @State private var isOpen = true
    private var content: some View {
        ScrollViewReader { proxy in
            let _ = Presenter.inside = proxy
            Rows("up")
        }
        .frame(width: 200)
    }
    var body: some View {
        if kind == "sheet" { Text("base").sheet(isPresented: $isOpen) { content } }
        else { Text("base").popover(isPresented: $isOpen) { content } }
    }
}

private struct Generations: View {
    let probe: Probe, lazy: Bool
    @State private var generation = 0
    var body: some View {
        let _ = probe.generation = $generation
        ScrollViewReader { proxy in
            let _ = probe.proxies["it"] = proxy
            if lazy { LazyRows("g\(generation)") } else { Rows("g\(generation)") }
        }
    }
}

/// In a host of its own, which can update without its reader's.
private struct Changing: View {
    let probe: Probe
    @State private var first = 0
    var body: some View {
        let _ = probe.generation = $first
        ScrollView {
            VStack(spacing: 0) { ForEach(first..<(first + 100), id: \.self) { Text("row \($0)").frame(height: 30) } }
        }
    }
}

private struct Growing: View {
    let probe: Probe, lazy: Bool
    var target: (Int) -> Int = { $0 - 1 }
    @State private var count = 50
    @State private var other = 0
    private var rows: some View { ForEach(0..<count, id: \.self) { Text("row \($0)").frame(height: 30) } }
    var body: some View {
        let _ = (probe.generation, probe.other, probe.built) = ($count, $other, count)
        ScrollViewReader { proxy in
            let _ = probe.proxies["it"] = proxy
            Text("other \(other)")
            ScrollView { if lazy { LazyVStack(spacing: 0) { rows } } else { VStack(spacing: 0) { rows } } }
                .frame(height: 150)
                .onChange(of: count) { _, new in proxy.scrollTo(target(new)) }
        }
    }
}

private struct Fitting: View {
    let probe: Probe
    @State private var row = 0
    var body: some View {
        let _ = probe.generation = $row
        ScrollViewReader { proxy in
            ViewThatFits {
                VStack { Text(String(repeating: "too long to fit ", count: 20)); Rows("hidden") }
                Rows("shown")
            }
            .onChange(of: row) { proxy.scrollTo($1) }
        }
    }
}
