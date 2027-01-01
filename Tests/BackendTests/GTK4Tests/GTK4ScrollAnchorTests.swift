import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `scrollTo(_:anchor:)` goes where it does in SwiftUI on macOS, where the
/// numbers here were measured (#703).
final class GTK4ScrollAnchorTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
        proxy = nil
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.05)
    }

    private static let quarter = UnitPoint(x: 0, y: 0.25)

    /// 50 rows of 40 in 200 points. From, anchor, and the offsets for the rows
    /// 2, 20, 26 and 49.
    private static let table: [(from: Double, anchor: UnitPoint?, offsets: [Double])] = [
        (0, nil, [0, 640, 880, 1800]), (1000, nil, [80, 800, 1000, 1800]), (1800, nil, [80, 800, 1040, 1800]),
    ] + [0, 1000, 1800].flatMap { from -> [(Double, UnitPoint?, [Double])] in
        [(from, .top, [80, 800, 1040, 1800]), (from, .center, [0, 720, 960, 1800]), (from, .bottom, [0, 640, 880, 1800]),
         (from, quarter, [40, 760, 1000, 1800]), (from, .leading, [0, 720, 960, 1800])]
    }

    private func checkTable(_ name: String, above: Double = 0, file: StaticString = #filePath, line: UInt = #line,
                            _ view: some View) throws {
        show(view.frame(width: 200, height: 200))
        for (from, anchor, offsets) in Self.table {
            for (row, expected) in zip([2, 20, 26, 49], offsets) {
                try setOffset(from + above)
                proxy?.scrollTo(row, anchor: anchor)
                settleWindows(atLeast: 0.12)
                // At the very top, what is above may come into view.
                let wanted = expected == 0 && (anchor != nil || from > 0) ? max(0, above + unclamped(row, anchor)) : expected + above
                XCTAssertEqual(try offset(), wanted, accuracy: 1,
                               "\(name): row \(row) at \(String(describing: anchor)) from \(from)", file: file, line: line)
            }
        }
        tearDown()
    }

    private func unclamped(_ row: Int, _ anchor: UnitPoint?) -> Double {
        Double(row) * 40 + (anchor?.y ?? 0) * (40 - 200)
    }

    func testAStack() throws {
        try checkTable("VStack", Reading { ScrollView { VStack(spacing: 0) { manyRows() } } })
        try checkTable("own ids", Reading { ScrollView { VStack(spacing: 0) {
            ForEach(0..<50, id: \.self) { n in Text("row \(n)").frame(width: 100, height: 40).id(n) }
        } } })
    }

    func testALazyStack() throws {
        try checkTable("LazyVStack", Reading { ScrollView { LazyVStack(spacing: 0) { manyRows() } } })
    }

    func testALazyStackBesideOthers() throws {
        try checkTable("below a header", above: 70, Reading { ScrollView { VStack(spacing: 0) {
            Color.blue.frame(width: 100, height: 70)
            LazyVStack(spacing: 0) { manyRows() }
        } } })
    }

    /// The lazy stack is out of view at first.
    func testALazyStackFarBelow() throws {
        for anchor in [nil, .top, .center] as [UnitPoint?] {
            show(Reading { ScrollView { VStack(spacing: 0) {
                Color.blue.frame(width: 100, height: 700)
                LazyVStack(spacing: 0) { manyRows() }
            } } }.frame(width: 200, height: 200))
            for row in [20, 2] {
                try setOffset(0)
                proxy?.scrollTo(row, anchor: anchor)
                settleWindows(atLeast: 0.15)
                XCTAssertEqual(try offset(), 700 + unclamped(row, anchor ?? .bottom), accuracy: 1, "\(row) \(String(describing: anchor))")
            }
            tearDown()
        }
    }

    func testAViewInALazyRow() throws {
        try checkTable("own ids", Reading { ScrollView { LazyVStack(spacing: 0) {
            ForEach(100..<150, id: \.self) { n in Text("row \(n - 100)").frame(width: 100, height: 40).id(n - 100) }
        } } })
    }

    func testALazyGrid() throws {
        try checkTable("LazyVGrid", Reading { ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 0)], spacing: 0) { manyRows() }
        } })
    }

    // MARK: - Rows of any height

    /// Wherever the rows are, the anchor of the row is at the anchor of the
    /// visible area, unless the content ends there.
    private func checkAnchors(_ name: String, count: Int, height: @escaping (Int) -> Double, line: UInt = #line,
                              _ view: some View) throws {
        show(view.frame(width: 300, height: 200))
        for anchor in [UnitPoint.top, .center, .bottom, Self.quarter] {
            for row in [count / 2, 3, count - 4, count / 3, 1, count - 1, 0] {
                proxy?.scrollTo(row, anchor: anchor)
                settleWindows(atLeast: 0.15)
                let adjustment = try self.adjustment(), page = gtk_adjustment_get_page_size(adjustment)
                let value = gtk_adjustment_get_value(adjustment), end = gtk_adjustment_get_upper(adjustment) - page
                let label = try XCTUnwrap(self.label("row \(row)"), "\(name): no row \(row)", line: line)
                let area = try XCTUnwrap(gtk_widget_get_ancestor(label, gtk_scrolled_window_get_type()))
                var bounds = graphene_rect_t()
                XCTAssertNotEqual(gtk_widget_compute_bounds(label, area, &bounds), 0)
                let middle = Double(bounds.origin.y + bounds.size.height / 2), length = height(row)
                let wanted = anchor.y * (page - length) + length / 2
                let text = "\(name): row \(row) at \(anchor.y): \(middle), not \(wanted); \(value) of \(end)"
                // At an end it is nearer to that.
                if value < 1 { XCTAssertLessThanOrEqual(middle, wanted + 1.5, text, line: line) }
                else if value > end - 1 { XCTAssertGreaterThanOrEqual(middle, wanted - 1.5, text, line: line) }
                else { XCTAssertEqual(middle, wanted, accuracy: 1.5, text, line: line) }
            }
        }
        tearDown()
    }

    func testRowsOfSeveralHeights() throws {
        let height: (Int) -> Double = { Double(20 + ($0 * 37) % 90) }
        func rows(_ count: Int) -> some View {
            ForEach(0..<count, id: \.self) { Text("row \($0)").frame(width: 100, height: CGFloat(height($0))) }
        }
        try checkAnchors("VStack", count: 60, height: height, Reading { ScrollView { VStack { rows(60) } } })
        try checkAnchors("LazyVStack", count: 300, height: height, Reading { ScrollView { LazyVStack { rows(300) } } })
        try checkAnchors("LazyVStack below", count: 300, height: height, Reading { ScrollView { VStack {
            Text("top"); LazyVStack { rows(300) }; Text("end")
        } } })
    }

    /// The padding of a row, and the line below it, are part of it.
    func testAList() throws {
        for count in [50, 600] {
            try checkAnchors("List of \(count)", count: count, height: { _ in 57 },
                             Reading { List { manyRows(count) } })
        }
    }

    // MARK: - The other cases

    /// 300 high at 500, in 200: from above its top, from below its bottom.
    func testARowHigherThanTheView() throws {
        for (lazy, isWhole) in [(false, true), (true, false), (true, true)] {
            func content() -> some View {
                ForEach(0..<21, id: \.self) { n in Text("row \(n)").frame(width: 100, height: n == 10 ? 300 : 50) }
            }
            show(Reading {
                if lazy, isWhole { ScrollView { LazyVStack(spacing: 0) { content() } } }
                else { ScrollView { if lazy { LazyVStack(spacing: 0) { content() } } else { VStack(spacing: 0) { content() } } } }
            }.frame(width: 200, height: 200))
            // So that a lazy stack has measured all of its rows.
            for offset in stride(from: 0.0, through: 1100, by: 100) { try setOffset(offset) }
            for (from, anchor, expected) in [(0.0, nil, 500.0), (1000, nil, 600), (550, nil, 550), (0, .top, 500), (0, .center, 550),
                                             (0, .bottom, 600), (1000, .top, 500), (1100, .center, 550), (1100, .bottom, 600)] as [(Double, UnitPoint?, Double)] {
                try setOffset(from)
                proxy?.scrollTo(10, anchor: anchor)
                settleWindows(atLeast: 0.15)
                XCTAssertEqual(try offset(), expected, accuracy: 1, "lazy \(lazy), whole \(isWhole), from \(from), \(String(describing: anchor))")
            }
            tearDown()
        }
    }

    /// Never built before: GTK takes it for as long as the others.
    func testARowHigherThanTheViewNeverBuilt() throws {
        func content(_ tall: Int) -> some View {
            ForEach(0..<100, id: \.self) { n in Text("row \(n)").frame(width: 100, height: n == tall ? 300 : 50) }
        }
        for row in [10, 60] {
            for isWhole in [true, false] {
                for from in [0.0, 4000] {
                    for anchor in [.top, .center, .bottom, nil] as [UnitPoint?] {
                        show(Reading {
                            if isWhole { ScrollView { LazyVStack(spacing: 0) { content(row) } } }
                            else { ScrollView { VStack(spacing: 0) { LazyVStack(spacing: 0) { content(row) } } } }
                        }.frame(width: 200, height: 200))
                        try setOffset(from)
                        proxy?.scrollTo(row, anchor: anchor)
                        settleWindows(atLeast: 0.3)
                        let text = "row \(row), whole \(isWhole), from \(from), \(String(describing: anchor))"
                        // Its middle in the view: the offset may still be an estimate.
                        let part = anchor?.y ?? (from == 0 ? 0 : 1)
                        XCTAssertEqual(try middle("row \(row)"), 150 - part * 100, accuracy: 1.5, text)
                        tearDown()
                    }
                }
            }
        }
    }

    /// GTK's own scrolling can leave the list without rows for a moment, or end
    /// far from the target: all rows higher than the view, and blocks of high
    /// and low ones.
    func testRowsGTKMisjudges() throws {
        let heights: [(String, (Int) -> CGFloat)] = [("high", { _ in 300 }), ("blocks", { $0 / 20 % 2 == 0 ? 800 : 30 })]
        for (name, height) in heights {
            for isWhole in [true, false] {
                for (from, row) in [(0, 250), (0, 490), (0.5, 10), (1, 10), (1, 250)] as [(Double, Int)] {
                    func rows() -> some View {
                        ForEach(0..<500, id: \.self) { Text("row \($0)").frame(width: 100, height: height($0)) }
                    }
                    show(Reading {
                        if isWhole { ScrollView { LazyVStack(spacing: 0) { rows() } } }
                        else { ScrollView { VStack(spacing: 0) { LazyVStack(spacing: 0) { rows() } } } }
                    }.frame(width: 200, height: 200))
                    let adjustment = try adjustment()
                    gtk_adjustment_set_value(adjustment, from * gtk_adjustment_get_upper(adjustment))
                    settleWindows(atLeast: 0.1)
                    proxy?.scrollTo(row, anchor: .center)
                    settleWindows(atLeast: 0.3)
                    XCTAssertEqual(try middle("row \(row)"), 100, accuracy: 1.5, "\(name), row \(row), whole \(isWhole), from \(from)")
                    tearDown()
                }
            }
        }
    }

    /// A view with an id deep in a lazy row that is longer than the view.
    func testAViewInALongLazyRow() throws {
        for isWhole in [true, false] {
            func sections() -> some View {
                ForEach(0..<8, id: \.self) { section in VStack(spacing: 0) { ForEach(0..<20, id: \.self) { n in
                    Text("item \(section) \(n)").frame(width: 100, height: 50).id("\(section) \(n)")
                } } }
            }
            show(Reading {
                if isWhole { ScrollView { LazyVStack(spacing: 0) { sections() } } }
                else { ScrollView { VStack(spacing: 0) { LazyVStack(spacing: 0) { sections() } } } }
            }.frame(width: 200, height: 200))
            for (from, anchor, item, expected) in [
                (0.0, .top, 12, 600.0), (0, .center, 12, 525), (0, nil, 12, 450), (900, nil, 12, 600), (900, .bottom, 2, 0),
                (500, nil, 12, 500), (0, .top, 0, 0), (700, nil, 2, 100), (900, .top, 23, 1150), (900, .center, 23, 1075),
            ] as [(Double, UnitPoint?, Int, Double)] {
                try setOffset(from)
                proxy?.scrollTo("\(item / 20) \(item % 20)", anchor: anchor)
                settleWindows(atLeast: 0.15)
                XCTAssertEqual(try offset(), expected, accuracy: 1,
                               "whole \(isWhole), item \(item), from \(from), \(String(describing: anchor))")
            }
            tearDown()
        }
    }

    func testHorizontally() throws {
        func rows() -> some View { ForEach(0..<50, id: \.self) { Text("row \($0)").frame(width: 40, height: 100) } }
        for (name, view) in [("HStack", AnyView(ScrollView(.horizontal) { HStack(spacing: 0) { rows() } })),
                             ("LazyHStack", AnyView(ScrollView(.horizontal) { LazyHStack(spacing: 0) { rows() } }))] {
            show(Reading { view }.frame(width: 200, height: 200))
            for (anchor, expected) in [(nil, 640), (.leading, 800), (.center, 720), (.trailing, 640), (.top, 720), (.bottom, 720)]
                as [(UnitPoint?, Double)] {
                try setOffset(0, .horizontal)
                proxy?.scrollTo(20, anchor: anchor)
                settleWindows(atLeast: 0.15)
                XCTAssertEqual(try offset(.horizontal), expected, accuracy: 1, "\(name), \(String(describing: anchor))")
            }
            tearDown()
        }
    }

    func testBothAxes() throws {
        show(Reading { ScrollView([.horizontal, .vertical]) { VStack(spacing: 0) { ForEach(0..<30, id: \.self) { line in
            HStack(spacing: 0) { ForEach(0..<30, id: \.self) { Text("row \(line) \($0)").frame(width: 80, height: 40).id("\(line) \($0)") } }
        } } } }.frame(width: 200, height: 200))
        for (anchor, x, y) in [(nil, 680, 640), (.topLeading, 800, 800), (.center, 740, 720), (UnitPoint(x: 1, y: 0.25), 680, 760)]
            as [(UnitPoint?, Double, Double)] {
            try setOffset(0)
            try setOffset(0, .horizontal)
            proxy?.scrollTo("20 10", anchor: anchor)
            settleWindows(atLeast: 0.1)
            XCTAssertEqual(try offset(.horizontal), x, accuracy: 1, "\(String(describing: anchor))")
            XCTAssertEqual(try offset(), y, accuracy: 1, "\(String(describing: anchor))")
        }
    }

    /// Only the innermost scroll view moves.
    func testAScrollViewInAnother() throws {
        func rows() -> some View { ForEach(0..<50, id: \.self) { Text("row \($0)").frame(width: 100, height: 40) } }
        for (name, inner) in [("VStack", AnyView(ScrollView { VStack(spacing: 0) { rows() } })),
                              ("LazyVStack", AnyView(ScrollView { LazyVStack(spacing: 0) { rows() } })),
                              ("List", AnyView(List { rows() })), ("long List", AnyView(List { manyRows(600) }))] {
            show(Reading { ScrollView { VStack(spacing: 0) {
                Color.blue.frame(width: 100, height: 500)
                inner.frame(width: 200, height: 200)
                Color.red.frame(width: 100, height: 900)
            } } }.frame(width: 250, height: 300))
            let label = try XCTUnwrap(self.label("row 0")), type = gtk_scrolled_window_get_type()
            let innerWindow = try XCTUnwrap(gtk_widget_get_ancestor(label, type))
            let outerWindow = try XCTUnwrap(gtk_widget_get_ancestor(gtk_widget_get_parent(innerWindow), type))
            let outer = gtk_scrolled_window_get_vadjustment(OpaquePointer(outerWindow))
            for (from, anchor) in [(0.0, nil), (0, .top), (450, nil), (450, .center), (900, .bottom)] as [(Double, UnitPoint?)] {
                gtk_adjustment_set_value(outer, from)
                settleWindows(atLeast: 0.1)
                proxy?.scrollTo(anchor == nil ? 2 : 20, anchor: anchor)
                settleWindows(atLeast: 0.2)
                XCTAssertEqual(gtk_adjustment_get_value(outer), from, "\(name), \(from), \(String(describing: anchor))")
                // A lazy one out of view has no rows to show.
                if from == 450, anchor != nil {
                    let inner = gtk_scrolled_window_get_vadjustment(OpaquePointer(innerWindow))
                    XCTAssertGreaterThan(gtk_adjustment_get_value(inner), 700, name)
                }
            }
            tearDown()
        }
    }

    /// The rows of the inner one are where the target is.
    func testARowOfScrollViews() throws {
        show(Reading { ScrollView { VStack(spacing: 0) { ForEach(0..<20, id: \.self) { line in
            ScrollView(.horizontal) { HStack(spacing: 0) { ForEach(0..<30, id: \.self) {
                Text("row \(line) \($0)").frame(width: 50, height: 60).id("\(line) \($0)")
            } } }
        } } } }.frame(width: 200, height: 200))
        proxy?.scrollTo("15 20", anchor: .leading)
        settleWindows(atLeast: 0.15)
        let type = gtk_scrolled_window_get_type()
        let inner = try XCTUnwrap(gtk_widget_get_ancestor(try XCTUnwrap(label("row 15 20")), type))
        let outer = try XCTUnwrap(gtk_widget_get_ancestor(gtk_widget_get_parent(inner), type))
        XCTAssertEqual(gtk_adjustment_get_value(gtk_scrolled_window_get_hadjustment(OpaquePointer(inner))), 1000, accuracy: 1)
        XCTAssertEqual(gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(OpaquePointer(outer))), 0)
    }

    /// Several columns, and spacing between the rows.
    func testAGridOfSeveralColumns() throws {
        show(Reading { ScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(0..<300, id: \.self) { Text("row \($0)").frame(width: 50, height: 40) }
            }
        } }.frame(width: 240, height: 200))
        // Cell 151 is in the row 50.
        for (anchor, expected) in [(.top, 2500), (.center, 2420), (.bottom, 2340), (nil, 2340)] as [(UnitPoint?, Double)] {
            try setOffset(0)
            proxy?.scrollTo(151, anchor: anchor)
            settleWindows(atLeast: 0.15)
            XCTAssertEqual(try offset(), expected, accuracy: 1, "\(String(describing: anchor))")
        }
    }

    /// A view with its own id is the row's content, as in a short List.
    func testOwnIDsInAList() throws {
        func list(_ count: Int) -> some View {
            List { ForEach(1000..<(1000 + count), id: \.self) { n in
                Text("row \(n - 1000)").frame(width: 100, height: 40).id(n - 1000)
            } }
        }
        try checkAnchors("List of 50", count: 50, height: { _ in 57 }, Reading { list(50) })
        // A long one knows the ids in the rows that are built.
        show(Reading { list(600) }.frame(width: 300, height: 200))
        for (anchor, expected) in [(.top, 570), (.center, 498.5), (.bottom, 427)] as [(UnitPoint, Double)] {
            try setOffset(520)
            proxy?.scrollTo(10, anchor: anchor)
            settleWindows(atLeast: 0.15)
            XCTAssertEqual(try offset(), expected, accuracy: 1.5, "\(anchor)")
        }
    }

    /// From the right, the row 20 comes in at the left.
    func testFromRightToLeft() throws {
        let direction = gtk_widget_get_default_direction()
        gtk_widget_set_default_direction(GTK_TEXT_DIR_RTL)
        defer { gtk_widget_set_default_direction(direction) }
        func rows() -> some View { ForEach(0..<50, id: \.self) { Text("row \($0)").frame(width: 40, height: 100) } }
        show(Reading { ScrollView(.horizontal) { LazyHStack(spacing: 0) { rows() } } }.frame(width: 200, height: 200))
        for (from, expected) in [(1800.0, 1160.0), (0, 1000)] {
            try setOffset(from, .horizontal)
            proxy?.scrollTo(20)
            settleWindows(atLeast: 0.15)
            XCTAssertEqual(try offset(.horizontal), expected, accuracy: 1)
        }
    }

    /// The content got too short for its old offset, and the target is in
    /// place: the old offset must not come back later.
    func testAlreadyThereAfterARebuild() throws {
        for lazy in [false, true] {
            let model = Count()
            show(Shrinking(model: model, lazy: lazy).frame(width: 200, height: 200))
            try setOffset(1500)
            model.count = 12
            settleWindows(atLeast: 0.4)
            XCTAssertEqual(try offset(), 0, accuracy: 1, "lazy \(lazy)")
            for _ in 0..<80 {
                gtk_widget_queue_resize(try XCTUnwrap(windows.last.flatMap { gtk_window_get_child($0) }))
                settleWindows(atLeast: 0.01)
            }
            XCTAssertEqual(try offset(), 0, accuracy: 1, "lazy \(lazy), later")
            tearDown()
        }
    }

    /// Only the lazy stack's own rows lose the theme's padding.
    func testAListInALazyRowKeepsItsPadding() throws {
        show(ScrollView { LazyVStack(spacing: 0) {
            List { Text("inner").frame(width: 50, height: 40) }.frame(width: 150, height: 120)
        } }.frame(width: 200, height: 200))
        let inner = try XCTUnwrap(label("inner"))
        // The styles added last win: another lazy stack adds its own.
        show(ScrollView { LazyVStack { Text("other") } })
        let row = try XCTUnwrap(gtk_widget_get_ancestor(inner, gtk_list_box_row_get_type()))
        var bounds = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(row, row, &bounds), 0)
        XCTAssertEqual(bounds.size.height, 57, accuracy: 1)
    }

    /// A lazy stack is corrected before a frame is drawn: no frame shows the
    /// row elsewhere on the way.
    func testNoFrameInBetween() throws {
        show(Reading { ScrollView { LazyVStack(spacing: 0) { manyRows(500) } } }.frame(width: 200, height: 200))
        let clock = try XCTUnwrap(gtk_widget_get_frame_clock(try XCTUnwrap(windows.last.map { widgetPointer($0) })))
        let seen = Seen(try adjustment())
        let handler = g_signal_connect_data(gpointer(clock), "after-paint", unsafeBitCast({ _, data in
            let seen = Unmanaged<Seen>.fromOpaque(data!).takeUnretainedValue()
            seen.offsets.append(gtk_adjustment_get_value(seen.adjustment))
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self), Unmanaged.passUnretained(seen).toOpaque(), nil,
            GConnectFlags(rawValue: 0))
        proxy?.scrollTo(250, anchor: .center)
        settleWindows(atLeast: 0.3)
        g_signal_handler_disconnect(gpointer(clock), handler)
        XCTAssertEqual(try offset(), 250 * 40 - 80, accuracy: 1)
        XCTAssertEqual(Set(seen.offsets.map { $0.rounded() }).subtracting([0]), [9920], "\(seen.offsets)")
    }

    // MARK: - Helpers

    private final class Seen {
        let adjustment: UnsafeMutablePointer<GtkAdjustment>
        var offsets: [Double] = []
        init(_ adjustment: UnsafeMutablePointer<GtkAdjustment>) { self.adjustment = adjustment }
    }

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 400, 400)
        gtk_window_set_child(window, gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))))
        gtk_window_present(window)
        settleWindows(atLeast: 0.15)
    }

    private func adjustment(_ axis: Axis = .vertical) throws -> UnsafeMutablePointer<GtkAdjustment> {
        let window = OpaquePointer(try XCTUnwrap(descendant {
            g_type_check_instance_is_a(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GTypeInstance.self),
                                       gtk_scrolled_window_get_type()) != 0
        }, "no scroll view"))
        return axis == .vertical ? gtk_scrolled_window_get_vadjustment(window) : gtk_scrolled_window_get_hadjustment(window)
    }

    private func offset(_ axis: Axis = .vertical) throws -> Double { gtk_adjustment_get_value(try adjustment(axis)) }

    private func setOffset(_ offset: Double, _ axis: Axis = .vertical) throws {
        gtk_adjustment_set_value(try adjustment(axis), offset)
        settleWindows(atLeast: 0.05)
        XCTAssertEqual(try self.offset(axis), offset, accuracy: 1, "can't start there")
    }

    /// The middle of a label, from the top of the scroll view it is in.
    private func middle(_ text: String) throws -> Double {
        let label = try XCTUnwrap(self.label(text), "no \(text)")
        XCTAssertNotEqual(gtk_widget_get_mapped(label), 0, "\(text) is out of view")
        var bounds = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(label, try XCTUnwrap(gtk_widget_get_ancestor(label, gtk_scrolled_window_get_type())),
                                                    &bounds), 0)
        return Double(bounds.origin.y + bounds.size.height / 2)
    }

    private func label(_ text: String) -> Widget? {
        descendant { gtk_swift_is_label($0) != 0 && String(cString: gtk_label_get_text(OpaquePointer($0))) == text }
    }

    private func descendant(where isIt: (Widget) -> Bool) -> Widget? {
        func find(_ widget: Widget) -> Widget? {
            if isIt(widget) { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
        return windows.last.flatMap { gtk_window_get_child($0) }.flatMap { find($0) }
    }
}

nonisolated(unsafe) private var proxy: ScrollViewProxy?

private func manyRows(_ count: Int = 50) -> some View {
    ForEach(0..<count, id: \.self) { Text("row \($0)").frame(width: 100, height: 40) }
}

private struct Reading<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollViewReader { reader in
            let _ = proxy = reader
            content()
        }
    }
}

private final class Count: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var count = 50
}

private struct Shrinking: View {
    @ObservedObject var model: Count
    let lazy: Bool
    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                if lazy { LazyVStack(spacing: 0) { manyRows(model.count) } } else { VStack(spacing: 0) { manyRows(model.count) } }
            }
            .onChange(of: model.count) { _ in reader.scrollTo(0, anchor: .top) }
        }
    }
}
