import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A custom view with several views in its body contributes each of them to
/// its container, with or without state, and keeps its state without a host
/// of its own (docs/proposals/multi-view-bodies.md).
final class GTK4MultiViewBodyTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        bindings = [:]; textBindings = [:]; log = []; bodies = 0; presses = 0
    }

    // MARK: - Layout

    func testStacksAndLists() throws {
        try assertLaidOutAs(["a", "b", "c"], "no state") { Two(); Text("c") }
        try assertLaidOutAs(["a", "b", "c"], "state") { StatefulTwo(); Text("c") }
        try assertLaidOutAs(["a", "b"], "alone") { StatefulTwo() }
        try assertLaidOutAs(["a", "b", "c"], "in a custom view") { Nested(); Text("c") }
        try assertLaidOutAs(["a", "b", "c"], "in a Group") { Group { StatefulTwo() }; Text("c") }
        try assertLaidOutAs(["a", "b", "c"], "in an AnyView") { AnyView(StatefulTwo()); Text("c") }
        try assertLaidOutAs(["1", "2", "c"], "a ForEach") { Each(count: 2); Text("c") }
        try assertLaidOutAs(["c"], "an empty ForEach") { Each(count: 0); Text("c") }
        try assertLaidOutAs(["x", "c"], "an empty body") { Text("x"); Empty(); Text("c") }
        try assertLaidOutAs(["x", "c"], "an empty view, modified") { Text("x"); EmptyView().padding(10); Text("c") }
        try assertLaidOutAs(["d", "e", "c"], "a body that is a GridRow") { OneRow(); Text("c") }
        try assertLaidOutAs(["a", "b", "extra", "c"], "a modifier that adds a view") {
            StatefulTwo().modifier(AddsOne()); Text("c")
        }
    }

    func testModifiersApplyToEachView() throws {
        func compare<A: View, B: View>(_ actual: A, _ expected: B, line: UInt = #line) throws {
            try XCTAssertEqual(places(HostAround { actual }), places(HostAround { expected }), line: line)
        }
        try compare(HStack { StatefulTwo().padding(10); Text("c") },
                    HStack { Text("a").padding(10); Text("b").padding(10); Text("c") })
        try compare(HStack { Two().frame(width: 60) }, HStack { Text("a").frame(width: 60); Text("b").frame(width: 60) })
        try compare(HStack { Two().modifier(Stacks()); Text("c") }, HStack { VStack { Text("a"); Text("b") }; Text("c") })
        try compare(StatefulTwo().padding(10), Two().padding(10))
        // On its own: one above the other, each padded.
        let alone = try places(HostAround { StatefulTwo().padding(10) })
        XCTAssertEqual(alone["a"]!.x, alone["b"]!.x)
        XCTAssertGreaterThan(alone["b"]!.y - alone["a"]!.y, 30)
    }

    func testSpacerActsInTheOuterStack() throws {
        let found = try places(HostAround { HStack { Text("x"); WithSpacer(); Text("c") }.frame(width: 300) })
        XCTAssertGreaterThan(found["a"]!.x - found["x"]!.x, 200)
        XCTAssertLessThan(found["c"]!.x - found["a"]!.x, 60)
    }

    func testGrids() throws {
        func compare<A: View, B: View>(_ actual: A, _ expected: B, line: UInt = #line) throws {
            try XCTAssertEqual(places(HostAround { actual }), places(HostAround { expected }), line: line)
        }
        let header = GridRow { Text("one"); Text("two"); Text("three") }
        try compare(Grid { header; GridRow { StatefulTwo(); Text("c") } },
                    Grid { header; GridRow { Text("a"); Text("b"); Text("c") } })
        try compare(Grid { header; StatefulTwo() }, Grid { header; Text("a"); Text("b") })
        try compare(Grid { header; TwoRows() },
                    Grid { header; GridRow { Text("a"); Text("b") }; GridRow { Text("d"); Text("e") } })
        try compare(Grid { header; OneRow() }, Grid { header; GridRow { Text("d"); Text("e") } })
        try compare(Grid { header; GridRow { Spanning(); Text("c") } },
                    Grid { header; GridRow { Text("a").gridCellColumns(2); Text("c") } })
        try compare(Grid(columns: 2) { StatefulTwo(); Text("c") }, Grid(columns: 2) { Text("a"); Text("b"); Text("c") })
        XCTAssertEqual(try places(HostAround { Grid { Each(count: 0) } }).count, 0)
    }

    // MARK: - State and appearance

    /// 2, 3, 0, then 1 view: the view and its siblings keep their state; a
    /// view in it that goes loses its own.
    func testTheNumberOfViewsChanges() throws {
        try assertCounts { HStack { Counted(); Item(name: "sib") } }
        try assertCounts { VStack { Counted(); Item(name: "sib") } }
        try assertCounts { ZStack { Counted(); Item(name: "sib") } }
        try assertCounts { List { Counted(); Item(name: "sib") } }
        try assertCounts { Grid(columns: 3) { Counted(); Item(name: "sib") } }
        try assertCounts { Grid { GridRow { Counted(); Item(name: "sib") } } }
    }

    private func assertCounts<V: View>(line: UInt = #line, @ViewBuilder _ content: @escaping () -> V) throws {
        spin() // The last window's views disappear.
        setUp()
        let window = try show(HostAround(content: content))
        defer { gtk_window_destroy(windowPointer(window)) }
        func expect(_ texts: [String], _ events: [String]) {
            XCTAssertEqual(places(in: window).keys.sorted(), texts.sorted(), line: line)
            XCTAssertEqual(log.sorted(), events.sorted(), line: line)
            log = []
        }
        expect(["k0:0", "k1:0", "sib:0"], ["k0 appears", "k1 appears", "sib appears"])
        set("sib", 7); set("k0", 3)
        expect(["k0:3", "k1:0", "sib:7"], [])
        set("count", 3)
        expect(["k0:3", "k1:0", "k2:0", "sib:7"], ["k2 appears"])
        set("count", 0)
        expect(["sib:7"], ["k0 disappears", "k1 disappears", "k2 disappears"])
        set("count", 1)
        expect(["k0:0", "sib:7"], ["k0 appears"])
    }

    func testViewsOfOneTypeDoNotShareState() throws {
        let window = try show(HostAround {
            HStack { Pair(name: "x"); Pair(name: "y"); ForEach([1, 2], id: \.self) { Pair(name: "e\($0)") } }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        set("y", 5); set("e2", 6)
        XCTAssertEqual(places(in: window).keys.filter { !$0.hasPrefix("|") }.sorted(), ["e1:0", "e2:6", "x:0", "y:5"])
    }

    // MARK: - Updates

    /// Each update builds with one evaluation of the body. (A description
    /// made for updating in place is a separate one, as for any view.)
    func testOneBodyEvaluationPerUpdate() throws {
        for list in [false, true] {
            setUp()
            let window = try show(HostAround {
                if list { List { Counted(); Text("c") } } else { HStack { Counted(); Text("c") } }
            })
            defer { gtk_window_destroy(windowPointer(window)) }
            XCTAssertEqual(bodies, 1)
            set("count", 3)
            XCTAssertEqual(bodies, 2)
        }
    }

    /// A text field beside the view, and one in it, keep their focus, text
    /// and cursor when the view changes.
    func testTextFieldsKeepTheirFocus() throws {
        for name in ["outside", "inside"] {
            setUp()
            let window = try show(HostAround { VStack { WithField(name: "inside"); Field(name: "outside") } })
            defer { gtk_window_destroy(windowPointer(window)) }
            func field() -> UnsafeMutablePointer<GtkWidget>? {
                all("GtkText", in: window).first { String(cString: gtk_editable_get_text(OpaquePointer($0))) == name }
            }
            gtk_widget_grab_focus(try XCTUnwrap(field()))
            gtk_editable_set_position(OpaquePointer(try XCTUnwrap(field())), 3)
            set("n", 1)
            XCTAssertNotNil(places(in: window)["n1"])
            let after = try XCTUnwrap(field(), "\(name) lost its text")
            XCTAssertEqual(gtk_window_get_focus(windowPointer(window)), after, name)
            XCTAssertEqual(gtk_editable_get_position(OpaquePointer(after)), 3, name)
        }
    }

    func testModelsReadInTheBody() throws {
        let observed = Published1(), observable = Observable1()
        let window = try show(HostAround {
            HStack { ReadsObject(model: observed); ReadsObservable(model: observable); ReadsWithoutStorage { observable.other } }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        observed.n = 1; spin()
        XCTAssertNotNil(places(in: window)["object 1"])
        for i in 1...3 {
            observable.n = i; spin()
            XCTAssertNotNil(places(in: window)["observable \(i)"])
        }
        observable.other = 4; spin()
        XCTAssertNotNil(places(in: window)["read 4"])
        observed.n = 2; spin()
        XCTAssertNotNil(places(in: window)["object 2"])
    }

    /// An object the view owns lives across rebuilds and updates in place,
    /// and is still observed after them.
    func testStateObject() throws {
        let window = try show(HostAround { VStack { OwnsObject(); Item(name: "sib"); Counted() } })
        defer { gtk_window_destroy(windowPointer(window)) }
        for i in 1...3 {
            owned?.n = i; spin()
            XCTAssertNotNil(places(in: window)["owned \(i)"])
            set("sib", i); set("count", i)
            XCTAssertNotNil(places(in: window)["owned \(i)"])
        }
    }

    func testFocusState() throws {
        let window = try show(HostAround { VStack { Focusing(); Field(name: "other") } })
        defer { gtk_window_destroy(windowPointer(window)) }
        gtk_widget_grab_focus(all("GtkText", in: window)[1]); spin()
        XCTAssertNotNil(places(in: window)["focused false"])
        gtk_widget_grab_focus(all("GtkText", in: window)[0]); spin()
        XCTAssertNotNil(places(in: window)["focused true"])
        gtk_widget_grab_focus(all("GtkText", in: window)[1]); spin()
        XCTAssertNotNil(places(in: window)["focused false"])
    }

    // MARK: - Updates in place

    /// A change that only touches texts, sliders and the like is applied in
    /// place, with the view's current state: a slider in the view, or beside
    /// it, isn't replaced while it is dragged.
    func testSlidersAreKept() throws {
        let window = try show(HostAround { VStack { WithSlider(name: "s"); WithSlider(name: "t") } })
        defer { gtk_window_destroy(windowPointer(window)) }
        let sliders = all("GtkScale", in: window)
        XCTAssertEqual(sliders.count, 2)
        for i in 1...3 {
            gtk_range_set_value(UnsafeMutableRawPointer(sliders[0]).assumingMemoryBound(to: GtkRange.self), Double(i)); settleWindows(atLeast: 0.15)
            XCTAssertEqual(Set(places(in: window).keys), ["s \(i)", "t \(i - 1)"])
            gtk_range_set_value(UnsafeMutableRawPointer(sliders[1]).assumingMemoryBound(to: GtkRange.self), Double(i)); settleWindows(atLeast: 0.15)
            XCTAssertEqual(Set(places(in: window).keys), ["s \(i)", "t \(i)"])
            XCTAssertEqual(all("GtkScale", in: window), sliders)
        }
    }

    /// Buttons in the view change its state after updates in place too, and
    /// one built with new inputs uses those.
    func testButtons() throws {
        let window = try show(ChangingInput())
        defer { gtk_window_destroy(windowPointer(window)) }
        func press() throws {
            let button = try XCTUnwrap(all("GtkButton", in: window).first)
            g_signal_emit_by_name_clicked(button); spin()
        }
        try press(); try press()
        XCTAssertNotNil(places(in: window)["total 2"], "\(places(in: window).keys)")
        set("step", 10)
        try press()
        XCTAssertNotNil(places(in: window)["total 12"], "\(places(in: window).keys)")
        XCTAssertEqual(presses, 3)
    }

    /// A view given a closure or a binding can't be compared with its last
    /// copy, so the host rebuilds; the state and the new values still show.
    func testInputsThatCannotBeCompared() throws {
        let window = try show(ParentOfBinding())
        defer { gtk_window_destroy(windowPointer(window)) }
        set("own", 2); set("shared", 3); set("own", 4)
        XCTAssertNotNil(places(in: window)["4 of 3"], "\(places(in: window).keys)")
    }

    /// An app's `==` may leave out what the view shows: a new title for the
    /// same id is a new input, as in SwiftUI.
    func testInputsThatAreEqualButNotTheSame() throws {
        func check<T>(_ name: String, _ make: @escaping (ById) -> T, _ title: @escaping (T) -> String,
                      line: UInt = #line) throws {
            setUp()
            let window = try show(ParentOfItem(make: make, title: title))
            defer { gtk_window_destroy(windowPointer(window)) }
            set("own", 5)
            XCTAssertEqual(Set(places(in: window).keys), ["title 0", "own 5", "c"], name, line: line)
            for version in [1, 2] {
                set("version", version)
                XCTAssertEqual(Set(places(in: window).keys), ["title \(version)", "own 5", "c"], name, line: line)
            }
        }
        try check("a struct", { $0 }, { $0.title })
        try check("a struct of numbers", { NumbersById(id: 1, version: Int($0.title.dropFirst(6))!) }, { "title \($0.version)" })
        try check("in an array", { [$0] }, { $0[0].title })
        try check("in an optional", { Optional($0) }, { $0!.title })
        try check("in an enum", { Holder.item($0) }, { if case .item(let item) = $0 { item.title } else { "" } })
        try check("in a dictionary", { ["k": $0] }, { $0["k"]!.title })
        try check("in a set", { Set([$0]) }, { $0.first!.title })
    }

    func testComparingInputs() {
        struct Plain { let a: Int; let b: [String]; let c: (Int, String?) }
        struct Input<T>: View { let value: T; @SwiftOpenUI.State var own = 0; var body: some View { Text("") } }
        func same<T>(_ a: T, _ b: T) -> Bool { gtkHaveSameInputs(Input(value: a), Input(value: b)) }
        enum Kind { case one, two, other(Plain) }
        let model = Published1()
        XCTAssertTrue(same(Plain(a: 1, b: ["x"], c: (1, nil)), Plain(a: 1, b: ["x"], c: (1, nil))))
        XCTAssertFalse(same(Plain(a: 1, b: ["x"], c: (1, nil)), Plain(a: 1, b: ["x"], c: (1, "y"))))
        XCTAssertFalse(same(Plain(a: 1, b: ["x"], c: (1, nil)), Plain(a: 1, b: ["z"], c: (1, nil))))
        XCTAssertTrue(same(Kind.one, .one))
        XCTAssertFalse(same(Kind.one, .two))
        XCTAssertFalse(same(Kind.other(Plain(a: 1, b: [], c: (1, nil))), .other(Plain(a: 2, b: [], c: (1, nil)))))
        let old = ById(id: 1, title: "old"), new = ById(id: 1, title: "new")
        XCTAssertEqual(old, new)
        XCTAssertTrue(same(old, old))
        XCTAssertFalse(same(old, new))
        XCTAssertFalse(same(NumbersById(id: 1, version: 1), NumbersById(id: 1, version: 2)))
        XCTAssertFalse(same([old], [new]))
        XCTAssertFalse(same(Optional(old), new))
        XCTAssertFalse(same(Holder.item(old), .item(new)))
        XCTAssertFalse(same(["k": old], ["k": new]))
        XCTAssertFalse(same(Set([old]), [new]))
        XCTAssertFalse(same(AlwaysEqual.one, .two))
        XCTAssertTrue(same(AlwaysEqual.one, .one))
        XCTAssertFalse(same(HidesItsMembers(title: "old"), HidesItsMembers(title: "new")))
        XCTAssertTrue(same(["x": [1, 2]], ["x": [1, 2]]))
        XCTAssertFalse(same(["x": [1, 2]], ["x": [1, 3]]))
        XCTAssertFalse(same(["x": 1], ["y": 1]))
        XCTAssertTrue(same(Set([1, 2, 3]), [3, 2, 1]))
        XCTAssertFalse(same(Set([1, 2]), [1, 3]))
        XCTAssertFalse(same(Optional(1), nil))
        XCTAssertFalse(same(nil, Optional(1)))
        XCTAssertTrue(same(Int?.none, nil))
        let day = Date(), id = UUID()
        XCTAssertTrue(same(day, day))
        XCTAssertFalse(same(day, day.addingTimeInterval(1)))
        XCTAssertTrue(same(id, id))
        XCTAssertFalse(same(id, UUID()))
        XCTAssertFalse(same(URL(string: "a:b"), URL(string: "a:c")))
        XCTAssertTrue(same(model, model))
        XCTAssertFalse(same(model, Published1()))
        XCTAssertFalse(same({ 1 }, { 1 }))
        XCTAssertFalse(same(Binding.constant(1), .constant(1)))
        XCTAssertTrue(gtkHaveSameInputs(ReadsObject(model: model), ReadsObject(model: model)))
        XCTAssertFalse(gtkHaveSameInputs(ReadsObject(model: model), ReadsObject(model: Published1())))
        XCTAssertTrue(gtkHaveSameInputs(ReadsEnvironment(), ReadsEnvironment()))
    }

    // MARK: - Roots and pages

    /// A window's root without state gets a host, for the views split in it.
    func testRootWithoutState() throws {
        let window = try show(gtkRenderRoot(HStack { Counted(); Text("c") }))
        defer { gtk_window_destroy(windowPointer(window)) }
        func expect(_ texts: Set<String>) {
            let found = places(in: window)
            XCTAssertEqual(Set(found.keys), texts)
            XCTAssertEqual(Set(found.values.map(\.y)).count, 1, "not side by side: \(found)")
        }
        expect(["k0:0", "k1:0", "c"])
        set("count", 3); set("k0", 2)
        expect(["k0:2", "k1:0", "k2:0", "c"])
    }

    /// A pushed page, in a window with and without state.
    func testPushedPage() throws {
        for hasHost in [true, false] {
            setUp()
            let stack = NavigationStack { NavigationLink("open") { HStack { Counted(); Text("page") } } }
            let window = try show(hasHost ? gtkRenderRoot(stack) : gtkRenderView(stack))
            defer { gtk_window_destroy(windowPointer(window)) }
            g_signal_emit_by_name_clicked(try XCTUnwrap(all("GtkButton", in: window).first { button in
                gtk_button_get_label(UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkButton.self)).map { String(cString: $0) } == "open"
                    || !all("GtkLabel", in: button).filter { String(cString: gtk_label_get_text(OpaquePointer($0))) == "open" }.isEmpty
            }))
            for _ in 0..<8 { spin() }
            set("count", 3); set("k2", 5)
            let found = places(in: window)
            XCTAssertNotNil(found["k2:5"], "\(hasHost): \(found.keys)")
            XCTAssertEqual(found["k2:5"]?.y, found["page"]?.y, "\(hasHost)")
        }
    }

    // MARK: - Long lists

    /// A long List of views that are one view each doesn't evaluate the
    /// bodies of rows that aren't shown.
    func testLongListDoesNotEvaluateItsRows() throws {
        let window = try show(HostAround { List { ForEach(0..<5000) { NumberedRow(number: $0) } } })
        defer { gtk_window_destroy(windowPointer(window)) }
        XCTAssertGreaterThan(bodies, 0)
        XCTAssertLessThan(bodies, 1000)
    }

    /// The rows of a long List, from views of several views each, keep their
    /// state when they scroll away and back.
    func testLongListRowsKeepTheirState() throws {
        let window = try show(HostAround {
            List { ForEach(0..<300) { i in Pair(name: "p\(i)"); Item(name: "i\(i)") } }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        set("p1", 5); set("i1", 6)
        XCTAssertTrue(shownTexts(in: window).isSuperset(of: ["p1:5", "i1:6"]))
        let list = OpaquePointer(try XCTUnwrap(all("GtkListView", in: window).first))
        gtk_list_view_scroll_to(list, 899, GTK_LIST_SCROLL_NONE, nil)
        for _ in 0..<4 { spin() }
        XCTAssertFalse(shownTexts(in: window).contains("i1:6"), "didn't scroll")
        gtk_list_view_scroll_to(list, 0, GTK_LIST_SCROLL_NONE, nil)
        for _ in 0..<4 { spin() }
        XCTAssertTrue(shownTexts(in: window).isSuperset(of: ["p1:5", "i1:6"]))
    }

    /// The same for a view that is split inside a row.
    func testSplitViewInALazyRow() throws {
        let window = try show(HostAround {
            List { ForEach(0..<900) { i in HStack { Pair(name: "p\(i)"); Text("row \(i)") } } }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        set("p1", 5)
        XCTAssertTrue(shownTexts(in: window).contains("p1:5"))
        let list = { OpaquePointer(self.all("GtkListView", in: window)[0]) }
        gtk_list_view_scroll_to(list(), 899, GTK_LIST_SCROLL_NONE, nil)
        for _ in 0..<4 { spin() }
        XCTAssertFalse(shownTexts(in: window).contains("p1:5"), "didn't scroll")
        gtk_list_view_scroll_to(list(), 0, GTK_LIST_SCROLL_NONE, nil)
        for _ in 0..<4 { spin() }
        XCTAssertTrue(shownTexts(in: window).contains("p1:5"))
    }

    /// A list view in an `AnyView` splits into rows whichever element it is.
    func testErasedRows() throws {
        let window = try show(HostAround {
            List { ForEach(0..<2) { i in i == 0 ? AnyView(Text("x")) : AnyView(StatefulTwo()) } }
        })
        defer { gtk_window_destroy(windowPointer(window)) }
        XCTAssertEqual(all("GtkListBoxRow", in: window).count, 3)
    }

    // MARK: - What stays as it was

    /// An app's view that makes its own widgets isn't split, and has a row
    /// for each in a List.
    func testViewsThatDrawThemselves() throws {
        let window = try show(HostAround { List { DrawsTwo() } })
        defer { gtk_window_destroy(windowPointer(window)) }
        XCTAssertEqual(all("GtkListBoxRow", in: window).count, 2)
        XCTAssertEqual(shownTexts(in: window), ["drawn 1", "drawn 2"])
        let stack = try show(HostAround { HStack { DrawsOne(); Text("c") } })
        defer { gtk_window_destroy(windowPointer(stack)) }
        XCTAssertEqual(shownTexts(in: stack), ["drawn 1", "c"])
    }

    /// A safe-area inset's parts are described in the order of its widgets,
    /// which canvases are matched by.
    func testInsetsAreDescribedInOrder() {
        for edge in [VerticalEdge.top, .bottom] {
            log = []
            _ = gtkDescribeView(Logs(name: "content").safeAreaInset(edge: edge) { Logs(name: "inset") })
            XCTAssertEqual(log, edge == .top ? ["inset", "content"] : ["content", "inset"])
        }
    }

    // MARK: - Helpers

    private struct Place: Equatable, CustomStringConvertible { let x: Int, y: Int; var description: String { "(\(x),\(y))" } }

    /// `content` is laid out in each container as `texts` written out are.
    private func assertLaidOutAs<V: View>(
        _ texts: [String], _ name: String, line: UInt = #line, @ViewBuilder _ content: @escaping () -> V
    ) throws {
        func compare<A: View, B: View>(_ container: String, _ actual: @autoclosure @escaping () -> A, _ expected: B) throws {
            XCTAssertEqual(try places(HostAround { actual() }), try places(HostAround { expected }), "\(name), \(container)", line: line)
        }
        let written = ForEach(texts, id: \.self) { Text($0) }
        try compare("HStack", HStack(spacing: 20) { content() }, HStack(spacing: 20) { written })
        try compare("VStack", VStack(alignment: .leading) { content() }, VStack(alignment: .leading) { written })
        try compare("ZStack", ZStack { content() }, ZStack { written })
        try compare("List", List { content() }, List { written })
        try compare("HStack with a Spacer", HStack { content(); Spacer() }, HStack { written; Spacer() })
    }

    private func set(_ name: String, _ value: Int, line: UInt = #line) {
        guard let binding = bindings[name] else { return XCTFail("no \(name)", line: line) }
        binding.wrappedValue = value
        spin()
    }

    private func places<V: View>(_ view: V) throws -> [String: Place] {
        let window = try show(view)
        defer { gtk_window_destroy(windowPointer(window)) }
        return places(in: window)
    }

    private func show<V: View>(_ view: V) throws -> UnsafeMutablePointer<GtkWidget> { try show(gtkRenderView(view)) }

    private func show(_ content: OpaquePointer) throws -> UnsafeMutablePointer<GtkWidget> {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 420, 320)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(content))
        gtk_window_present(windowPointer(window))
        spin()
        return window
    }

    private func all(_ type: String, in root: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
        var found = gtkTestWidgetTypeName(root) == type ? [root] : []
        var child = gtk_widget_get_first_child(root)
        while let c = child { found += all(type, in: c); child = gtk_widget_get_next_sibling(c) }
        return found
    }

    private func shownTexts(in window: UnsafeMutablePointer<GtkWidget>) -> Set<String> {
        // Not the window's title, a label on Wayland.
        Set((gtk_window_get_child(windowPointer(window)).map { all("GtkLabel", in: $0) } ?? []).map { String(cString: gtk_label_get_text(OpaquePointer($0))) })
    }

    /// Every label by its text, with its center in the window.
    private func places(in window: UnsafeMutablePointer<GtkWidget>) -> [String: Place] {
        var found: [String: Place] = [:]
        for label in gtk_window_get_child(windowPointer(window)).map({ all("GtkLabel", in: $0) }) ?? [] {
            var bounds = graphene_rect_t()
            guard gtk_widget_get_mapped(label) != 0, gtk_widget_compute_bounds(label, window, &bounds) != 0 else { continue }
            found[String(cString: gtk_label_get_text(OpaquePointer(label)))] = Place(
                x: Int((bounds.origin.x + bounds.size.width / 2).rounded()), y: Int((bounds.origin.y + bounds.size.height / 2).rounded()))
        }
        return found
    }

    private func spin() { settleWindows(atLeast: 0.03) }
}

private func g_signal_emit_by_name_clicked(_ button: UnsafeMutablePointer<GtkWidget>) {
    gtk_widget_activate(button)
    settleWindows(atLeast: 0.35)
}

nonisolated(unsafe) private var bindings: [String: Binding<Int>] = [:]
nonisolated(unsafe) private var textBindings: [String: Binding<String>] = [:]
nonisolated(unsafe) private var log: [String] = []
nonisolated(unsafe) private var bodies = 0
nonisolated(unsafe) private var presses = 0

/// Not a description of a copy.
private var isBuilding: Bool { gtkCurrentPassLifecycle()?.recorder.isInPass == true }
private func keep(_ name: String, _ binding: Binding<Int>) { if isBuilding { bindings[name] = binding } }

private struct HostAround<V: View>: View {
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder let content: () -> V
    init(@ViewBuilder content: @escaping () -> V) { self.content = content }
    var body: some View { content() }
}

private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct StatefulTwo: View {
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View { Text("a"); Text("b") }
}
private struct Nested: View { var body: some View { StatefulTwo() } }
private struct Each: View { let count: Int; var body: some View { ForEach(Array(0..<count), id: \.self) { Text("\($0 + 1)") } } }
private struct Empty: View { var body: some View { EmptyView() } }
private struct OneRow: View { var body: some View { GridRow { Text("d"); Text("e") } } }
private struct TwoRows: View {
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View { GridRow { Text("a"); Text("b") }; GridRow { Text("d"); Text("e") } }
}
private struct Spanning: View { @ViewBuilder var body: some View { Text("a").gridCellColumns(2); EmptyView() } }
private struct WithSpacer: View { @SwiftOpenUI.State private var n = 0; @ViewBuilder var body: some View { Spacer(); Text("a") } }
private struct AddsOne: ViewModifier { @ViewBuilder func body(content: Content) -> some View { content; Text("extra") } }
private struct Stacks: ViewModifier { func body(content: Content) -> some View { VStack { content } } }

private struct Counted: View {
    @SwiftOpenUI.State private var count = 2
    var body: some View {
        keep("count", $count)
        if isBuilding { bodies += 1 }
        return ForEach(Array(0..<count), id: \.self) { i in Item(name: "k\(i)") }
    }
}

private struct Item: View {
    let name: String
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        keep(name, $n)
        return Text("\(name):\(n)")
            .onAppear { log.append("\(name) appears") }.onDisappear { log.append("\(name) disappears") }
    }
}

private struct Pair: View {
    let name: String
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View {
        let _ = keep(name, $n)
        Text("\(name):\(n)")
        Text("|\(name)")
    }
}

private struct NumberedRow: View {
    let number: Int
    var body: some View { bodies += 1; return Text("row \(number)") }
}

private struct Field: View {
    let name: String
    @SwiftOpenUI.State private var text = ""
    init(name: String) { self.name = name; _text = SwiftOpenUI.State(wrappedValue: name) }
    var body: some View { TextField("", text: $text) }
}

private struct WithField: View {
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var text: String
    init(name: String) { _text = SwiftOpenUI.State(wrappedValue: name) }
    @ViewBuilder var body: some View {
        let _ = keep("n", $n)
        Text("n\(n)")
        TextField("", text: $text)
    }
}

private struct WithSlider: View {
    let name: String
    @SwiftOpenUI.State private var value = 0.0
    @ViewBuilder var body: some View {
        Text("\(name) \(Int(value))")
        Slider(value: $value, in: 0...10)
    }
}

private struct ChangingInput: View {
    @SwiftOpenUI.State private var step = 1
    var body: some View {
        keep("step", $step)
        return VStack { Adder(step: step); Text("c") }
    }
}

private struct Adder: View {
    let step: Int
    @SwiftOpenUI.State private var total = 0
    @ViewBuilder var body: some View {
        Text("total \(total)")
        Button("add") { total += step; presses += 1 }
    }
}

/// Equal when the ids are.
private struct ById: Hashable {
    let id: Int
    let title: String
    static func == (a: ById, b: ById) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
private struct NumbersById: Equatable {
    let id: Int
    let version: Int
    static func == (a: NumbersById, b: NumbersById) -> Bool { a.id == b.id }
}
private enum Holder: Equatable { case none, item(ById) }
private enum AlwaysEqual: Equatable, CustomStringConvertible {
    case one, two
    static func == (a: AlwaysEqual, b: AlwaysEqual) -> Bool { true }
    var description: String { "same" }
}
private struct HidesItsMembers: Equatable, CustomReflectable {
    let title: String
    static func == (a: HidesItsMembers, b: HidesItsMembers) -> Bool { true }
    var customMirror: Mirror { Mirror(self, children: []) }
}

private struct ParentOfItem<T>: View {
    let make: (ById) -> T
    let title: (T) -> String
    @SwiftOpenUI.State private var version = 0
    init(make: @escaping (ById) -> T, title: @escaping (T) -> String) { (self.make, self.title) = (make, title) }
    var body: some View {
        keep("version", $version)
        shownTitle = { ($0 as? T).map(title) ?? "" }
        return HStack { ShowsItem(value: make(ById(id: 1, title: "title \(version)"))); Text("c") }
    }
}
nonisolated(unsafe) private var shownTitle: (Any) -> String = { _ in "" }
private struct ShowsItem<T>: View {
    let value: T
    @SwiftOpenUI.State private var own = 0
    @ViewBuilder var body: some View {
        let _ = keep("own", $own)
        Text(shownTitle(value))
        Text("own \(own)")
    }
}

private struct ParentOfBinding: View {
    @SwiftOpenUI.State private var shared = 0
    var body: some View {
        keep("shared", $shared)
        return HStack { UsesBinding(shared: $shared); Text("c") }
    }
}

private struct UsesBinding: View {
    @Binding var shared: Int
    @SwiftOpenUI.State private var own = 0
    @ViewBuilder var body: some View {
        let _ = keep("own", $own)
        Text("\(own) of \(shared)")
        Text("|")
    }
}

private final class Published1: SwiftOpenUI.ObservableObject { @SwiftOpenUI.Published var n = 0 }
@Observable private final class Observable1 { var n = 0; var other = 0 }

nonisolated(unsafe) private var owned: Published1?
private struct OwnsObject: View {
    @SwiftOpenUI.StateObject private var model = Published1()
    @ViewBuilder var body: some View {
        let _ = { if isBuilding { owned = model } }()
        Text("owned \(model.n)"); Text("|w")
    }
}
private struct Focusing: View {
    @SwiftOpenUI.FocusState private var isFocused: Bool
    @SwiftOpenUI.State private var text = "field"
    @ViewBuilder var body: some View { Text("focused \(isFocused)"); TextField("", text: $text).focused($isFocused) }
}

private struct Logs: View { let name: String; var body: some View { log.append(name); return Text(name) } }
private struct DrawsTwo: View, GTKMultiChildRenderable {
    @ViewBuilder var body: some View { Text("a"); Text("b") }
    func gtkRenderChildren() -> [OpaquePointer] { [gtkRenderView(Text("drawn 1")), gtkRenderView(Text("drawn 2"))] }
}
private struct DrawsOne: View, GTKRenderable {
    @ViewBuilder var body: some View { Text("a"); Text("b") }
    func gtkCreateWidget() -> OpaquePointer { gtkRenderView(Text("drawn 1")) }
}

private struct ReadsObject: View {
    @SwiftOpenUI.ObservedObject var model: Published1
    @ViewBuilder var body: some View { Text("object \(model.n)"); Text("|o") }
}
private struct ReadsObservable: View {
    let model: Observable1
    @ViewBuilder var body: some View { Text("observable \(model.n)"); Text("|b") }
}
private struct ReadsWithoutStorage: View {
    let read: () -> Int
    @ViewBuilder var body: some View { Text("read \(read())"); Text("|r") }
}
private struct ReadsEnvironment: View {
    @SwiftOpenUI.Environment(\.colorScheme) private var scheme
    @SwiftOpenUI.Environment(Observable1.self) private var model
    @SwiftOpenUI.State private var n = 0
    var body: some View { Text("") }
}
