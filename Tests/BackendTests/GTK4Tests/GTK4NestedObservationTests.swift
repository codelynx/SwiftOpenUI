import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #449: an @Observable read in a child host belongs to that host alone.
/// Swift merges a nested tracking scope's reads into the enclosing one, so
/// a child built inside its parent's scope subscribed every ancestor too:
/// each change rebuilt the whole window and cancelled the child's drags.
final class GTK4NestedObservationTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        bodies = [:]
        Child.lastState = nil
        Expanding.lastState = nil
        TextWithMeter.lastState = nil
    }

    // MARK: - A child's reads stay in the child

    func testChildReadDoesNotRebuildTheParent() throws {
        let model = Model()
        let root = try render(Parent(model: model))
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(find("GtkButton", in: root))
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        let before = bodies["parent"]

        for n in 1...3 {
            model.value = n
            spin()
            XCTAssertTrue(labels(in: root).contains("value \(n)"), "child stale: \(labels(in: root))")
            XCTAssertEqual(bodies["parent"], before, "parent rebuilt at change \(n)")
            XCTAssertEqual(find("GtkButton", in: root), button, "parent's widget replaced at change \(n)")
        }
    }

    func testChildReadDoesNotRebuildAnyAncestor() throws {
        let model = Model()
        let root = try render(Grandparent(model: model))
        defer { g_object_unref(gpointer(root)) }
        let before = bodies
        model.value = 4
        spin()
        XCTAssertTrue(labels(in: root).contains("value 4"), "\(labels(in: root))")
        XCTAssertEqual(bodies["grandparent"], before["grandparent"])
        XCTAssertEqual(bodies["parent"], before["parent"])
    }

    /// Still so after the parent has rebuilt for a reason of its own, which
    /// builds the child again and keeps the child's @State.
    func testChildReadAfterAParentRebuild() throws {
        let model = Model()
        let root = try render(Parent(model: model))
        defer { g_object_unref(gpointer(root)) }
        Child.lastState?.wrappedValue = 9
        spin()
        click(try XCTUnwrap(find("GtkButton", in: root)))
        spin()
        XCTAssertEqual(buttonLabels(in: root), ["clicks 1"])
        XCTAssertTrue(labels(in: root).contains("local 9"), "\(labels(in: root))")
        let before = bodies["parent"]
        model.value = 2
        spin()
        XCTAssertTrue(labels(in: root).contains("value 2"), "\(labels(in: root))")
        XCTAssertTrue(labels(in: root).contains("local 9"), "\(labels(in: root))")
        XCTAssertEqual(bodies["parent"], before)
    }

    /// Through every container that renders its children outside the
    /// parent's scope.
    func testContainersKeepTheChildsReadsOut() throws {
        try assertIsolated("HStack") { child in HStack { child; Text("x") } }
        try assertIsolated("ZStack") { child in ZStack { Text("x"); child } }
        try assertIsolated("Group") { child in Group { Text("x"); child } }
        try assertIsolated("ForEach") { child in VStack { ForEach(0..<2) { _ in child } } }
        try assertIsolated("bare ForEach") { child in ForEach(0..<2) { _ in child } }
        try assertIsolated("if") { child in VStack { if true { child } } }
        try assertIsolated("AnyView") { AnyView($0) }
        try assertIsolated("ScrollView") { child in ScrollView { child } }
        try assertIsolated("Section") { child in Section("s") { child } }
        try assertIsolated("Form") { child in Form { child } }
        try assertIsolated("modifiers") {
            $0.padding().frame(width: 200).background(Color.red).foregroundColor(.blue)
                .font(.title).border(.green).opacity(0.5).disabled(false).cornerRadius(4)
        }
        try assertIsolated("overlay") { $0.overlay { Text("o") } }
        try assertIsolated("in overlay") { child in Text("o").overlay { child } }
        try assertIsolated("onAppear") { $0.onAppear {}.onDisappear {} }
        try assertIsolated("gesture") { $0.onTapGesture {}.onDrag(onChanged: { _ in }) }
        try assertIsolated("environment") { $0.environment(\.isEnabled, true) }
        try assertIsolated("TabView") { child in TabView { Tab("a") { child } } }
        try assertIsolated("NavigationStack") { child in
            NavigationStack { child.navigationTitle("t") }
        }
        try assertIsolated("sheet and alert") {
            $0.sheet(isPresented: .constant(false)) { Text("s") }
                .alert("a", isPresented: .constant(false), actions: [], message: "")
        }
        try assertIsolated("Grid") { child in Grid { GridRow { Text("x"); child } } }
        try assertIsolated("NavigationSplitView") { child in
            NavigationSplitView { Text("x") } detail: { child }
        }
        try assertIsolated("ViewModifier") { $0.modifier(Plain()) }
        try assertIsolated("Button label") { child in Button(action: {}) { child } }
        try assertIsolated("Menu label") { child in Menu(content: { Button("m") {} }, label: { child }) }
        try assertIsolated("Menu content") { child in Menu(content: { child }, label: { Text("m") }) }
        try assertIsolated("searchable") { $0.searchable(text: .constant("")) }
        try assertIsolated("contextMenu") { $0.contextMenu { MenuItem("m") {} } }
        // Titled: without a title, the stack looks for one in the child's body.
        try assertIsolated("NavigationLink label") { child in
            NavigationStack { NavigationLink(destination: { Text("d") }, label: { child }).navigationTitle("t") }
        }
        let focus = FocusState<Bool>(), field = FocusState<Int?>()
        try assertIsolated("focused") { $0.focused(focus.projectedValue) }
        try assertIsolated("focused(equals:)") { $0.focused(field.projectedValue, equals: 1) }
    }

    // MARK: - The parent's own reads still rebuild it

    func testParentReadingTheSamePropertyStillRebuilds() throws {
        let model = Model()
        let root = try render(ReadingParent(model: model))
        defer { g_object_unref(gpointer(root)) }
        for n in 1...3 {
            model.value = n
            spin()
            XCTAssertTrue(labels(in: root).contains("parent \(n)"), "\(labels(in: root))")
            XCTAssertTrue(labels(in: root).contains("value \(n)"), "\(labels(in: root))")
        }
    }

    /// Reads made while the parent's views render, after its body returned.
    func testReadsWhileRenderingStillRebuildTheParent() throws {
        try assertFollows("ForEach content") { m in
            VStack { ForEach(0..<1) { _ in Text("own \(m.value)") } }
        }
        try assertFollows("bare ForEach content") { m in ForEach(0..<1) { _ in Text("own \(m.value)") } }
        try assertFollows("ForEach in a modifier") { m in
            VStack { ForEach(0..<1) { _ in Text("own \(m.value)") }.padding() }
        }
        try assertFollows("List row") { m in List { ForEach(0..<1) { _ in Text("own \(m.value)") } } }
        try assertFollows("Section content") { m in
            Section("s") { ForEach(0..<1) { _ in Text("own \(m.value)") } }
        }
        try assertFollows("Grid cell") { m in Grid { GridRow { ForEach(0..<1) { _ in Text("own \(m.value)") } } } }
        try assertFollows("nested stateless view") { m in VStack { Stateless { "own \(m.value)" } } }
        try assertFollows("Button label") { m in Button(action: {}) { Text("own \(m.value)") } }
        try assertFollows("modifier body") { m in Text("x").modifier(Showing { "own \(m.value)" }) }
        try assertFollows("tab content") { m in
            TabView { Tab("a") { ForEach(0..<1) { _ in Text("own \(m.value)") } } }
        }
        try assertFollows("navigation content") { m in
            NavigationStack { ForEach(0..<1) { _ in Text("own \(m.value)") }.navigationTitle("t") }
        }
    }

    /// A binding read by a modifier around a child host, on a property the
    /// child reads too: the ambiguous case.
    func testBindingReadAroundAChildStillRebuildsTheParent() throws {
        let model = Model()
        let root = try render(PresentingParent(model: model))
        defer { g_object_unref(gpointer(root)) }
        let before = try XCTUnwrap(bodies["presenting"])
        model.flag = true
        spin()
        XCTAssertGreaterThan(try XCTUnwrap(bodies["presenting"]), before, "alert binding not tracked")
        model.flag = false
        spin()
    }

    /// A read only the parent makes, and only through a primitive marked
    /// `GTKRendersChildrenUntracked`, whose own code has to track it.
    func testReadsByMarkedPrimitivesStillRebuildTheParent() throws {
        func flag(_ m: Model) -> Binding<Bool> { Binding(get: { m.flag }, set: { m.flag = $0 }) }
        let setFlag: (Model) -> Void = { $0.flag = true }
        try assertRebuilds("sheet", change: setFlag) { m in
            Text("x").sheet(isPresented: flag(m)) { Text("s") }
        }
        try assertRebuilds("fullScreenCover", change: setFlag) { m in
            Text("x").fullScreenCover(isPresented: flag(m)) { Text("s") }
        }
        try assertRebuilds("popover", change: setFlag) { m in
            Text("x").popover(isPresented: flag(m)) { Text("s") }
        }
        try assertRebuilds("alert", change: setFlag) { m in
            Text("x").alert("a", isPresented: flag(m), actions: [], message: "")
        }
        try assertRebuilds("sheet(item:) binding", change: setFlag) { m in
            Text("x").sheet(item: Binding(get: { m.flag ? Item(id: 1) : nil }, set: { _ in })) { _ in Text("s") }
        }
        // The builder also runs during the build, to find a dismissal dialog.
        try assertRebuilds("sheet(item:) content", change: { $0.value = 1 }) { m in
            Text("x").sheet(item: .constant(Item(id: 1))) { _ in Text("s \(m.value)") }
        }
        try assertRebuilds("split view visibility", change: setFlag) { m in
            NavigationSplitView(columnVisibility: Binding(
                get: { m.flag ? .detailOnly : .all }, set: { _ in })) { Text("a") } detail: { Text("b") }
        }
        try assertRebuilds("search text", change: { $0.value = 1 }) { m in
            Text("x").searchable(text: Binding(get: { "\(m.value)" }, set: { _ in }))
        }
        try assertRebuilds("search isPresented", change: setFlag) { m in
            Text("x").searchable(text: .constant(""), isPresented: flag(m))
        }
    }

    /// A rebuild replaces the reads of the build before it, those a change
    /// didn't end included. Otherwise they pile up with every rebuild, and
    /// a property the view no longer reads still rebuilds it.
    func testARebuildDropsTheReadsOfTheBuildBefore() throws {
        let model = Model()
        model.flag = true
        let root = try render(ReadsWhileFlagged(model: model))
        defer { g_object_unref(gpointer(root)) }
        XCTAssertTrue(labels(in: root).contains("own 0"), "\(labels(in: root))")
        model.flag = false
        spin()
        XCTAssertTrue(labels(in: root).contains("off"), "\(labels(in: root))")
        let before = bodies["flagged"]
        model.value = 1
        spin()
        XCTAssertEqual(bodies["flagged"], before, "rebuilt for a property it no longer reads")
        model.flag = true
        spin()
        XCTAssertTrue(labels(in: root).contains("own 1"), "\(labels(in: root))")
        model.value = 2
        spin()
        XCTAssertTrue(labels(in: root).contains("own 2"), "\(labels(in: root))")
    }

    /// An action that changes, during the build, what the build has read:
    /// the view shows the new value, and the rebuilds settle.
    func testChangeDuringTheBuildSettles() throws {
        let model = Model()
        let root = try render(ChangesWhileBuilding(model: model))
        defer { g_object_unref(gpointer(root)) }
        for n in 1...3 {
            model.value = n
            spin()
            XCTAssertTrue(labels(in: root).contains("value \(n) copy \(n)"), "\(labels(in: root))")
            let settled = bodies["changing"]
            spin()
            XCTAssertEqual(bodies["changing"], settled, "still rebuilding")
        }
    }

    // MARK: - A child host built inside its parent's scope

    /// A primitive that isn't marked `GTKRendersChildrenUntracked` (an app's
    /// own, here `TrackedWhole`) is tracked as a whole, child hosts included.
    /// A child's own @State change must still leave the parent alone, and the
    /// parent must keep its own subscription.
    func testNestedChildsOwnStateDoesNotRebuildTheParent() throws {
        for grows in [false, true] {
            try assertStateStaysInChild("VStack", grows) { $0 }
            try assertStateStaysInChild("GeometryReader", grows) { child in GeometryReader { _ in child } }
            try assertStateStaysInChild("Button label", grows) { child in Button(action: {}) { child } }
            try assertStateStaysInChild("searchable", grows) { $0.searchable(text: .constant("")) }
            try assertStateStaysInChild("contextMenu", grows) { $0.contextMenu { MenuItem("m") {} } }
            try assertStateStaysInChild("Menu label", grows) { child in
                Menu(content: { Button("m") {} }, label: { child })
            }
            try assertStateStaysInChild("tracked whole", grows) { child in TrackedWhole { child } }
            try assertStateStaysInChild("nested twice", grows) { child in
                TrackedWhole { Nesting(content: TrackedWhole { child }) }
            }
        }
    }

    /// A lazy row with @State of its own follows the model after its parent
    /// rebuilt, wherever the lazy container is.
    func testStatefulLazyRowFollowsTheModelAfterAParentRebuild() throws {
        try assertKeptFollows("LazyVStack") { row in ScrollView { LazyVStack { ForEach(0..<3) { _ in row } } } }
        try assertKeptFollows("LazyVStack items") { row in
            ScrollView { LazyVStack([Item(id: 0), Item(id: 1)]) { _ in row } }
        }
        try assertKeptFollows("List") { row in List { ForEach(0..<3) { _ in row } } }
        try assertKeptFollows("LazyVStack, searchable") { row in
            ScrollView { LazyVStack { ForEach(0..<3) { _ in row } } }.searchable(text: .constant(""))
        }
        try assertKeptFollows("List, searchable") { row in
            List { ForEach(0..<3) { _ in row } }.searchable(text: .constant(""))
        }
        try assertKeptFollows("LazyVStack, contextMenu") { row in
            ScrollView { LazyVStack { ForEach(0..<3) { _ in row } } }.contextMenu { MenuItem("m") {} }
        }
        try assertKeptFollows("LazyVStack, tracked whole") { row in
            TrackedWhole { ScrollView { LazyVStack { ForEach(0..<3) { _ in row } } } }
        }
        try assertKeptFollows("LazyVStack, GeometryReader") { row in
            GeometryReader { _ in ScrollView { LazyVStack { ForEach(0..<3) { _ in row } } } }
        }
    }

    /// An open popover, sheet or cover is kept while its parent rebuilds, so
    /// its content must keep its own subscriptions.
    func testOpenPresentationFollowsTheModelAfterAParentRebuild() throws {
        let open = Binding<Bool>(get: { true }, set: { _ in })
        for whole in [false, true] {
            @ViewBuilder func around<V: View>(_ view: V) -> some View {
                if whole { TrackedWhole { view } } else { view }
            }
            let name = whole ? ", tracked whole" : ""
            try assertKeptFollows("popover" + name) { row in around(Text("x").popover(isPresented: open) { row }) }
            try assertKeptFollows("sheet" + name) { row in around(Text("x").sheet(isPresented: open) { row }) }
            try assertKeptFollows("cover" + name) { row in around(Text("x").fullScreenCover(isPresented: open) { row }) }
        }
    }

    /// #472: rebuilding the parent replaces the child's host, which must not
    /// leave its observers on a property that never changes. Not covered: a
    /// child inside an app's own container, tracked whole (`TrackedWhole`),
    /// whose scopes can't be ended.
    func testParentRebuildsDoNotAddObservers() throws {
        try assertObserversStayFlat("VStack") { $0 }
        try assertObserversStayFlat("GeometryReader") { child in GeometryReader { _ in child } }
        try assertObserversStayFlat("Button label") { child in Button(action: {}) { child } }
        try assertObserversStayFlat("Menu label") { child in Menu(content: { Button("m") {} }, label: { child }) }
        try assertObserversStayFlat("Menu content") { child in Menu(content: { child }, label: { Text("m") }) }
        try assertObserversStayFlat("searchable") { $0.searchable(text: .constant("")) }
        try assertObserversStayFlat("contextMenu") { $0.contextMenu { MenuItem("m") {} } }
        try assertObserversStayFlat("NavigationLink label") { child in
            NavigationStack { NavigationLink(destination: { Text("d") }, label: { child }) }
        }
        let focus = FocusState<Bool>(), field = FocusState<Int?>()
        try assertObserversStayFlat("focused") { $0.focused(focus.projectedValue) }
        try assertObserversStayFlat("focused(equals:)") { $0.focused(field.projectedValue, equals: 1) }
        try assertObserversStayFlat("LazyVStack") { child in
            ScrollView { LazyVStack { ForEach(0..<1) { _ in child } } }
        }
        try assertObserversStayFlat("LazyHStack") { child in
            ScrollView(.horizontal) { LazyHStack { ForEach(0..<1) { _ in child } } }
        }
        try assertObserversStayFlat("LazyVGrid") { child in
            ScrollView { LazyVGrid(columns: [GridItem(.flexible())]) { ForEach(0..<1) { _ in child } } }
        }
        try assertObserversStayFlat("OutlineGroup") { child in
            OutlineGroup([Item(id: 1)], id: \.id, children: \.none) { _ in child }
        }
    }

    // MARK: - Drags

    /// The issue's second case: a knob in a child host, drawn from the
    /// model its drag changes.
    func testDragInAChildHostSurvivesModelChanges() throws {
        let model = Model()
        let root = try render(KnobParent(model: model))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }
        let before = bodies["knobParent"]

        emit("begin", on: gesture)
        for n in 1...17 {
            emit("drag-update", on: gesture, Double(n), 0)
            spin()
            XCTAssertEqual(model.value, n, "drag-update \(n) not delivered")
            XCTAssertEqual(find("GtkDrawingArea", in: root), area, "widget replaced at update \(n)")
            guard dragGesture(in: root) == gesture else { return XCTFail("drag cancelled at update \(n)") }
        }
        XCTAssertEqual(bodies["knobParent"], before, "parent rebuilt mid-drag")
        emit("end", on: gesture)
        spin()
        XCTAssertTrue(labels(in: root).contains("knob 17"), "\(labels(in: root))")
        XCTAssertEqual(bodies["knobParent"], before)
    }

    /// The other way round: a drag in the parent, whose update describes the
    /// child host's view. That doesn't subscribe the parent to the child's
    /// reads, so the child's changes then leave the parent and its drag alone.
    func testChildsChangesDoNotReachAParentBeingDragged() throws {
        let model = Model(), ticker = Model()
        let root = try render(DragWithMeter(model: model, ticker: ticker))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 1, 0)
        spin()
        XCTAssertEqual(model.value, 1)
        let before = bodies["dragWithMeter"]
        for n in 1...4 {
            // Free the child's old label only after the new one exists, so
            // the new one can't get its address, which would hide a parent
            // still using the old one.
            let oldLabel = try XCTUnwrap(find("GtkLabel", in: root))
            g_object_ref(gpointer(oldLabel))
            ticker.value = n * 10
            spin()
            g_object_unref(gpointer(oldLabel))
            XCTAssertTrue(labels(in: root).contains("meter \(n * 10)"), "\(labels(in: root))")
            XCTAssertEqual(bodies["dragWithMeter"], before, "parent re-evaluated at tick \(n)")
            XCTAssertEqual(find("GtkDrawingArea", in: root), area, "widget replaced at tick \(n)")
            guard dragGesture(in: root) == gesture else { return XCTFail("drag cancelled at tick \(n)") }
        }
        emit("end", on: gesture)
        spin()
    }

    /// A child inside a container keeps updating while something else in the
    /// parent is dragged, and its change doesn't rebuild the dragged view.
    func testNestedChildUpdatesDuringADragInTheParent() throws {
        try assertUpdatesDuringDrag("Button label") { meter in Button(action: {}) { meter } }
        try assertUpdatesDuringDrag("contextMenu") { $0.contextMenu { MenuItem("m") {} } }
        try assertUpdatesDuringDrag("searchable") { $0.searchable(text: .constant("")) }
        try assertUpdatesDuringDrag("Menu label") { meter in Menu(content: { Button("m") {} }, label: { meter }) }
        // Tracked whole, the child's read rebuilds the parent.
        try assertUpdatesDuringDrag("tracked whole", rebuildsParent: true) { meter in TrackedWhole { meter } }
    }

    /// A menu, a context menu or a button with a stateful label doesn't end
    /// a drag beside or inside it, though the parent reads what the drag
    /// changes. What these show follows the drag.
    func testDragGoesOnBesideMenusAndStatefulLabels() throws {
        try assertDragGoesOn("nothing") { drag, v in VStack { drag; Text("side \(v)") } }
        try assertDragGoesOn("Menu") { drag, v in
            VStack { drag; Menu(content: { Button("m \(v)") {}; Text("in menu \(v)") }, label: { Text("side \(v)") }) }
        }
        try assertDragGoesOn("Menu with a title") { drag, v in
            VStack { drag; Text("side \(v)"); Menu("menu") { Button("m") {} } }
        }
        try assertDragGoesOn("contextMenu beside") { drag, v in
            VStack { drag; Text("side \(v)").contextMenu { MenuItem("m \(v)") {} } }
        }
        try assertDragGoesOn("contextMenu on the dragged view") { drag, v in
            VStack { drag.contextMenu { MenuItem("m") {} }; Text("side \(v)") }
        }
        try assertDragGoesOn("contextMenu around") { drag, v in
            VStack { drag; Text("side \(v)") }.contextMenu { MenuItem("m") {} }
        }
        try assertDragGoesOn("stateful label") { drag, v in
            VStack { drag; Text("side \(v)"); Button(action: {}) { Nesting(content: Text("fixed")) } }
        }
        let other = Model()
        try assertDragGoesOn("observing label", during: { other.value += 1 },
                             check: { ["meter \(other.value)"] }) { drag, v in
            VStack { drag; Button(action: {}) { HStack { Text("side \(v)"); Meter(model: other) } } }
        }
    }

    /// What isn't compared during a drag is up to date once it ends, and
    /// when there is no drag.
    func testMenusAreRefreshedAfterADrag() throws {
        var fired: [Int] = []
        let model = Model()
        let root = try render(DragAround(model: model) { drag, v in
            VStack { drag; Menu(content: { Button("m") { fired.append(v) } }, label: { Text("side \(v)") }) }
        })
        defer { g_object_unref(gpointer(root)) }
        func press() throws {
            var button: Widget?
            walk(root) { if GTKButtonBox.id(of: $0) != nil { button = $0 } }
            click(try XCTUnwrap(button))
        }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 3, 0)
        spin()
        emit("end", on: gesture)
        spin()
        try press()
        model.value = 8
        spin()
        try press()
        XCTAssertEqual(fired, [3, 8])
        XCTAssertTrue(labels(in: root).contains("side 8"), "\(labels(in: root))")
    }

    /// The menu of a `.contextMenu` has its new items after the drag.
    func testContextMenuItemsAfterADrag() throws {
        var fired: [Int] = []
        let model = Model()
        let root = try render(DragAround(model: model) { drag, v in
            VStack { drag; Text("side \(v)").contextMenu { MenuItem("m") { fired.append(v) } } }
        })
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 3, 0)
        spin()
        XCTAssertEqual(dragGesture(in: root), gesture)
        emit("end", on: gesture)
        spin()
        var label: Widget?
        walk(root) {
            if gtk_swift_is_label($0) != 0, let t = gtk_label_get_text(OpaquePointer($0)),
               String(cString: t) == "side 3" { label = $0 }
        }
        _ = gtk_widget_activate_action_variant(try XCTUnwrap(label), "menu.action0", nil)
        XCTAssertEqual(fired, [3])
    }

    private func assertDragGoesOn<V: View>(
        _ name: String, line: UInt = #line, during: () -> Void = {}, check: () -> [String] = { [] },
        @ViewBuilder _ wrap: @escaping (DragKnob, Int) -> V
    ) throws {
        let model = Model()
        let root = try render(DragAround(model: model, wrap: wrap))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root), name, line: line)
        emit("begin", on: gesture)
        for n in 1...5 {
            emit("drag-update", on: gesture, Double(n), 0)
            during()
            spin()
            XCTAssertEqual(model.value, n, "\(name): drag", line: line)
            guard dragGesture(in: root) == gesture else {
                return XCTFail("\(name): drag cancelled at \(n)", line: line)
            }
            for text in ["side \(n)"] + check() {
                XCTAssertTrue(labels(in: root).contains(text), "\(name): \(text) not in \(labels(in: root))", line: line)
            }
        }
        emit("end", on: gesture)
        spin()
        XCTAssertTrue(labels(in: root).contains("side 5"), "\(name): \(labels(in: root))", line: line)
    }

    // MARK: - A child's widgets replaced since the parent last looked

    /// The child rebuilt during the drag, so the parent's next in-place
    /// update must find the child's new label, not use its freed one.
    func testDragGoesOnAfterAChildRebuilt() throws {
        let model = Model(), ticker = Model()
        try assertDragGoesOn(DragWithMeter(model: model, ticker: ticker), model: model) { n in
            ticker.value = n * 10
        } check: { root, n in
            XCTAssertTrue(labels(in: root).contains("meter \(n * 10)"), "\(labels(in: root))")
        }
    }

    /// The same with a child whose widgets no longer line up with its
    /// description, which is of a copy with fresh state.
    func testDragGoesOnAfterAChildChangedShape() throws {
        let model = Model()
        try assertDragGoesOn(DragWithExpanding(model: model), model: model) { n in
            Expanding.lastState?.wrappedValue = n
        } check: { root, n in
            XCTAssertEqual(labels(in: root).filter { $0.hasPrefix("row") }.count, n + 1)
        }
    }

    /// The in-place update outside a drag, for the parent's own @State.
    func testStateUpdateInPlaceAfterAChildRebuilt() throws {
        let ticker = Model()
        let root = try render(TextWithMeter(ticker: ticker))
        defer { g_object_unref(gpointer(root)) }
        let own = try XCTUnwrap(find("GtkLabel", in: root))
        g_object_ref(gpointer(own))
        defer { g_object_unref(gpointer(own)) }
        for n in 1...3 {
            try replacingLabel("meter", in: root) { ticker.value = n * 10 }
            TextWithMeter.lastState?.wrappedValue = n
            spin()
            XCTAssertEqual(labels(in: root), ["own \(n)", "meter \(n * 10)"])
            XCTAssertEqual(find("GtkLabel", in: root), own, "rebuilt instead of updated at \(n)")
        }
    }

    // MARK: - Assertions

    private func assertDragGoesOn<V: View>(_ view: V, model: Model, line: UInt = #line,
                                           change: (Int) -> Void, check: (Widget, Int) -> Void) throws {
        let root = try render(view)
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        let area = try XCTUnwrap(find("GtkDrawingArea", in: root))
        g_object_ref(gpointer(area))
        defer { g_object_unref(gpointer(area)) }
        emit("begin", on: gesture)
        for n in 1...4 {
            emit("drag-update", on: gesture, Double(n), 0)
            spin()
            XCTAssertEqual(model.value, n, line: line)
            XCTAssertEqual(find("GtkDrawingArea", in: root), area, "widget replaced at \(n)", line: line)
            guard dragGesture(in: root) == gesture else {
                return XCTFail("drag cancelled at \(n)", line: line)
            }
            try replacingLabel(nil, in: root) { change(n) }
            check(root, n)
        }
        emit("end", on: gesture)
        spin()
        check(root, 4)
    }

    private func assertUpdatesDuringDrag<V: View>(_ name: String, rebuildsParent: Bool = false, line: UInt = #line,
                                                  @ViewBuilder _ wrap: @escaping (Meter) -> V) throws {
        let model = Model(), ticker = Model()
        let root = try render(DragBeside(model: model, ticker: ticker, wrap: wrap))
        defer { g_object_unref(gpointer(root)) }
        let gesture = try XCTUnwrap(dragGesture(in: root))
        emit("begin", on: gesture)
        emit("drag-update", on: gesture, 1, 0)
        spin()
        XCTAssertEqual(model.value, 1, "\(name): drag", line: line)
        // The parent reads what the drag changes. Beside a container with no
        // in-place update, that has rebuilt it already and ended the drag.
        let dragged = try XCTUnwrap(find("GtkDrawingArea", in: root), line: line)
        g_object_ref(gpointer(dragged))
        defer { g_object_unref(gpointer(dragged)) }
        ticker.value = 10
        spin()
        XCTAssertTrue(labels(in: root).contains("meter 10"), "\(name): stale \(labels(in: root))", line: line)
        XCTAssertEqual(find("GtkDrawingArea", in: root) != dragged, rebuildsParent, "\(name): rebuilt", line: line)
        if dragGesture(in: root) == gesture { emit("end", on: gesture) }
        spin()
    }

    private func assertKeptFollows<V: View>(_ name: String, line: UInt = #line,
                                            @ViewBuilder _ wrap: @escaping (ProbeReader) -> V) throws {
        probeSetRows = nil
        let model = Model()
        let root = try render(ProbeParent(probe: model, wrap: wrap))
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 300, 400)
        gtk_window_set_child(windowPointer(window), root)
        gtk_window_present(windowPointer(window))
        defer {
            for toplevel in toplevels() { gtk_window_destroy(windowPointer(toplevel)) }
            g_object_unref(gpointer(root))
            settle()
        }
        func shown() -> [String] { toplevels().flatMap { labels(in: $0) }.filter { $0.hasPrefix("probe") } }
        settle { shown().contains("probe 0") }
        XCTAssertTrue(shown().contains("probe 0"), "\(name): not shown", line: line)
        for n in 1...3 {
            try XCTUnwrap(probeSetRows, name, line: line)(n)
            settle { labels(in: root).contains("row \(n - 1)") }
            XCTAssertTrue(labels(in: root).contains("row \(n - 1)"), "\(name): parent not rebuilt", line: line)
            model.value = n
            settle { Set(shown()) == ["probe \(n)"] }
            XCTAssertEqual(Set(shown()), ["probe \(n)"], "\(name): stale after parent rebuild \(n)", line: line)
        }
    }

    private func toplevels() -> [Widget] {
        guard let list = gtk_window_get_toplevels() else { return [] }
        return (0..<g_list_model_get_n_items(list)).compactMap { i in
            guard let raw = g_list_model_get_item(list, i) else { return nil }
            defer { g_object_unref(raw) }
            return raw.assumingMemoryBound(to: GtkWidget.self)
        }
    }

    private func assertObserversStayFlat<V: View>(_ name: String, line: UInt = #line,
                                                  @ViewBuilder _ wrap: @escaping (ProbeReader) -> V) throws {
        ProbeParent<V>.setRows = nil
        let probe = Model()
        let root = try render(ProbeParent(probe: probe, wrap: wrap))
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 300, 300)
        gtk_window_set_child(windowPointer(window), root)
        gtk_window_present(windowPointer(window))
        defer {
            gtk_window_destroy(windowPointer(window))
            g_object_unref(gpointer(root))
            settle()
        }
        settle { labels(in: root).contains("probe 0") }
        var counts: [Int] = []
        for n in 1...6 {
            try XCTUnwrap(ProbeParent<V>.setRows, name, line: line)(n)
            settle { labels(in: root).filter { $0.hasPrefix("row") }.count == n && labels(in: root).contains("probe 0") }
            XCTAssertEqual(labels(in: root).filter { $0.hasPrefix("row") }.count, n, name, line: line)
            counts.append(GTKObservationScope.liveScopes)
        }
        XCTAssertGreaterThan(counts[0], 0, "\(name): not observed", line: line)
        XCTAssertEqual(counts.last, counts.first, "\(name): observers after each rebuild \(counts)", line: line)
        // Still subscribed.
        probe.value = 1
        settle { labels(in: root).contains("probe 1") }
        XCTAssertTrue(labels(in: root).contains("probe 1"), "\(name): stale \(labels(in: root))", line: line)
    }

    /// Run `change`, which rebuilds a child, and free the child's old label
    /// only after the new one exists. Otherwise the new one can get the old
    /// one's address, which hides a parent still using the old one.
    private func replacingLabel(_ prefix: String?, in root: Widget, _ change: () -> Void) throws {
        var old: Widget?
        walk(root) {
            guard old == nil, gtk_swift_is_label($0) != 0, let text = gtk_label_get_text(OpaquePointer($0)) else { return }
            if prefix.map({ String(cString: text).hasPrefix($0) }) ?? true { old = $0 }
        }
        let label = try XCTUnwrap(old)
        g_object_ref(gpointer(label))
        change()
        spin()
        g_object_unref(gpointer(label))
    }

    private func assertIsolated<V: View>(_ name: String, line: UInt = #line,
                                         @ViewBuilder _ wrap: @escaping (Meter) -> V) throws {
        bodies = [:]
        let model = Model()
        let root = try render(Wrapper(model: model, wrap: wrap))
        defer { g_object_unref(gpointer(root)) }
        XCTAssertTrue(labels(in: root).contains("meter 0"), "\(name): \(labels(in: root))", line: line)
        let before = bodies["wrapper"]
        model.value = 5
        spin()
        XCTAssertTrue(labels(in: root).contains("meter 5"), "\(name): child stale \(labels(in: root))", line: line)
        XCTAssertEqual(bodies["wrapper"], before, "\(name): parent rebuilt", line: line)
    }

    /// `grows`: the change adds a view, so the child rebuilds; otherwise it
    /// only changes a text, in place.
    private func assertStateStaysInChild<V: View>(_ name: String, _ grows: Bool, line: UInt = #line,
                                                  @ViewBuilder _ wrap: @escaping (Growing) -> V) throws {
        let name = "\(name), \(grows ? "rebuilt" : "in place")"
        bodies = [:]
        Growing.lastState = nil
        let model = Model()
        let root = try render(GrowingParent(model: model, grows: grows, wrap: wrap))
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 300, 300)
        gtk_window_set_child(windowPointer(window), root)
        gtk_window_present(windowPointer(window))
        defer {
            gtk_window_destroy(windowPointer(window))
            g_object_unref(gpointer(root))
            settle()
        }
        settle { Growing.lastState != nil && labels(in: root).contains("count 0") }
        let before = try XCTUnwrap(bodies["growingParent"])
        for n in 1...3 {
            try XCTUnwrap(Growing.lastState, name, line: line).wrappedValue = n
            settle { labels(in: root).contains("count \(n)") }
            XCTAssertTrue(labels(in: root).contains("count \(n)"), "\(name): child stale \(labels(in: root))", line: line)
            if grows {
                XCTAssertEqual(labels(in: root).filter { $0.hasPrefix("row") }.count, n, name, line: line)
            }
            XCTAssertEqual(bodies["growingParent"], before, "\(name): parent rebuilt at change \(n)", line: line)
        }
        for n in 1...2 {
            model.value = n
            settle { labels(in: root).contains("parent \(n)") }
            XCTAssertTrue(labels(in: root).contains("parent \(n)"),
                          "\(name): parent stale \(labels(in: root))", line: line)
        }
    }

    private func assertRebuilds<V: View>(_ name: String, line: UInt = #line, change: (Model) -> Void,
                                         @ViewBuilder _ content: @escaping (Model) -> V) throws {
        bodies = [:]
        let model = Model()
        let root = try render(Following(model: model, build: content))
        defer { g_object_unref(gpointer(root)) }
        let before = try XCTUnwrap(bodies["following"])
        change(model)
        spin()
        XCTAssertGreaterThan(try XCTUnwrap(bodies["following"]), before, "\(name): not tracked", line: line)
    }

    private func assertFollows<V: View>(_ name: String, line: UInt = #line,
                                        @ViewBuilder _ content: @escaping (Model) -> V) throws {
        let model = Model()
        let root = try render(Following(model: model, build: content))
        defer { g_object_unref(gpointer(root)) }
        for n in 1...3 {
            model.value = n
            spin()
            XCTAssertTrue(labels(in: root).contains("own \(n)"), "\(name): \(labels(in: root))", line: line)
        }
    }
}

// MARK: - Fixtures

nonisolated(unsafe) private var bodies: [String: Int] = [:]
private func count(_ name: String) { bodies[name, default: 0] += 1 }

@Observable private final class Model: @unchecked Sendable {
    var value = 0
    var flag = false
    var copy = 0
}

private struct Item: Identifiable {
    let id: Int
    var none: [Item]? { nil }
}

private struct Child: View {
    let model: Model
    nonisolated(unsafe) static var lastState: Binding<Int>?
    @SwiftOpenUI.State private var local = 1
    var body: some View {
        // First evaluation is the render; later describe passes use copies.
        if Child.lastState == nil { Child.lastState = $local }
        return VStack { Text("value \(model.value)"); Text("local \(local)") }
    }
}

private struct Parent: View {
    let model: Model
    @SwiftOpenUI.State private var clicks = 0
    var body: some View {
        count("parent")
        return VStack { Child(model: model); Button("clicks \(clicks)") { clicks += 1 } }
    }
}

private struct Grandparent: View {
    let model: Model
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        count("grandparent")
        return VStack { Parent(model: model); Text("g") }.padding()
    }
}

private struct ReadingParent: View {
    let model: Model
    var body: some View { VStack { Text("parent \(model.value)"); Child(model: model) } }
}

private struct Meter: View {
    let model: Model
    var body: some View { Text("meter \(model.value)") }
}

private struct Wrapper<V: View>: View {
    let model: Model
    let wrap: (Meter) -> V
    var body: some View {
        count("wrapper")
        return wrap(Meter(model: model))
    }
}

/// An app's own GTK container. It isn't marked `GTKRendersChildrenUntracked`,
/// so the host around it tracks it as a whole.
private struct TrackedWhole<V: View>: View, GTKRenderable {
    @ViewBuilder let content: V
    var body: Never { fatalError() }
    func gtkCreateWidget() -> OpaquePointer { gtkRenderView(content) }
}

private struct Growing: View {
    let grows: Bool
    nonisolated(unsafe) static var lastState: Binding<Int>?
    @SwiftOpenUI.State private var count = 0
    var body: some View {
        // First evaluation is the render; later describe passes use copies.
        if Growing.lastState == nil { Growing.lastState = $count }
        return VStack {
            Text("count \(count)")
            ForEach(0..<(grows ? count : 0)) { Text("row \($0)") }
        }
    }
}

private struct Nesting<V: View>: View {
    let content: V
    @SwiftOpenUI.State private var unused = 0
    var body: some View { VStack { content; Text("n") } }
}

private struct GrowingParent<V: View>: View {
    let model: Model
    let grows: Bool
    let wrap: (Growing) -> V
    var body: some View {
        count("growingParent")
        return VStack { Text("parent \(model.value)"); wrap(Growing(grows: grows)) }
    }
}

private struct DragBeside<V: View>: View {
    let model: Model
    let ticker: Model
    let wrap: (Meter) -> V
    var body: some View {
        let v = model.value
        return VStack {
            Canvas { ctx, size in
                ctx.rectangle(x: 0, y: 0, width: Double(v), height: Double(size.height))
                ctx.fill()
            }
            .frame(width: 200, height: 40)
            .onDrag(minimumDistance: 0, onChanged: { model.value = Int($0.translation.width) })
            wrap(Meter(model: ticker))
        }
    }
}

/// Reads what the drag of the knob it passes to `wrap` changes.
private struct DragAround<V: View>: View {
    let model: Model
    @ViewBuilder let wrap: (DragKnob, Int) -> V
    var body: some View { wrap(DragKnob(value: model.value) { model.value = $0 }, model.value) }
}

private struct DragKnob: View {
    let value: Int
    let set: (Int) -> Void
    var body: some View {
        Canvas { ctx, size in
            ctx.rectangle(x: 0, y: 0, width: Double(value), height: Double(size.height))
            ctx.fill()
        }
        .frame(width: 200, height: 40)
        .onDrag(minimumDistance: 0, onChanged: { set(Int($0.translation.width)) })
    }
}

private struct ProbeReader: View {
    let probe: Model
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("probe \(probe.value)") }
}

private struct ProbeParent<V: View>: View {
    let probe: Model
    let wrap: (ProbeReader) -> V
    static var setRows: ((Int) -> Void)? {
        get { probeSetRows }
        set { probeSetRows = newValue }
    }
    @SwiftOpenUI.State private var rows = 0
    var body: some View {
        let binding = $rows
        if probeSetRows == nil { probeSetRows = { binding.wrappedValue = $0 } }
        return VStack { wrap(ProbeReader(probe: probe)); ForEach(0..<rows) { Text("row \($0)") } }
    }
}
nonisolated(unsafe) private var probeSetRows: ((Int) -> Void)?

private struct Following<V: View>: View {
    let model: Model
    let build: (Model) -> V
    var body: some View {
        count("following")
        return build(model)
    }
}

private struct Stateless: View {
    let text: () -> String
    var body: some View { Text(text()) }
}

private struct Plain: ViewModifier {
    func body(content: Content) -> some View { content.padding() }
}

private struct Showing: ViewModifier {
    let text: () -> String
    func body(content: Content) -> some View { VStack { content; Text(text()) } }
}

private struct PresentingParent: View {
    let model: Model
    var body: some View {
        count("presenting")
        let model = model
        return FlagReader(model: model).alert(
            "a", isPresented: Binding(get: { model.flag }, set: { model.flag = $0 }), actions: [], message: "")
    }
}

private struct ChangesWhileBuilding: View {
    let model: Model
    var body: some View {
        count("changing")
        let model = model
        return Text("value \(model.value) copy \(model.copy)")
            .onChange(of: model.value) { model.copy = $0 }
    }
}

private struct ReadsWhileFlagged: View {
    let model: Model
    var body: some View {
        count("flagged")
        let model = model
        return VStack {
            if model.flag {
                ForEach(0..<1) { _ in Text("own \(model.value)") }
            } else {
                Text("off")
            }
        }
    }
}

private struct FlagReader: View {
    let model: Model
    var body: some View { Text(model.flag ? "on" : "off") }
}

private struct Knob: View {
    let model: Model
    var body: some View {
        let v = model.value
        return VStack {
            Canvas { ctx, size in
                ctx.rectangle(x: 0, y: 0, width: Double(v), height: Double(size.height))
                ctx.fill()
            }
            .frame(width: 200, height: 40)
            .onDrag(minimumDistance: 0, onChanged: { model.value = Int($0.translation.width) })
            Text("knob \(v)")
        }
    }
}

private struct KnobParent: View {
    let model: Model
    @SwiftOpenUI.State private var text = ""
    var body: some View {
        count("knobParent")
        // A TextField has no description, so a parent rebuild can't take the
        // in-place path: it replaces the knob and cancels the drag.
        return VStack { Knob(model: model); TextField("t", text: $text) }.padding()
    }
}

private struct Expanding: View {
    nonisolated(unsafe) static var lastState: Binding<Int>?
    @SwiftOpenUI.State private var extra = 0
    var body: some View {
        // First evaluation is the render; later describe passes use copies.
        if Expanding.lastState == nil { Expanding.lastState = $extra }
        return VStack { ForEach(0..<(extra + 1)) { Text("row \($0)") } }
    }
}

private struct DragWithExpanding: View {
    let model: Model
    var body: some View {
        let v = model.value
        return VStack {
            Canvas { ctx, size in
                ctx.rectangle(x: 0, y: 0, width: Double(v), height: Double(size.height))
                ctx.fill()
            }
            .frame(width: 200, height: 40)
            .onDrag(minimumDistance: 0, onChanged: { model.value = Int($0.translation.width) })
            Expanding()
        }
    }
}

private struct TextWithMeter: View {
    let ticker: Model
    nonisolated(unsafe) static var lastState: Binding<Int>?
    @SwiftOpenUI.State private var own = 0
    var body: some View {
        if TextWithMeter.lastState == nil { TextWithMeter.lastState = $own }
        return VStack { Text("own \(own)"); Meter(model: ticker) }
    }
}

private struct DragWithMeter: View {
    let model: Model
    let ticker: Model
    var body: some View {
        count("dragWithMeter")
        let v = model.value
        return VStack {
            Canvas { ctx, size in
                ctx.rectangle(x: 0, y: 0, width: Double(v), height: Double(size.height))
                ctx.fill()
            }
            .frame(width: 200, height: 40)
            .onDrag(minimumDistance: 0, onChanged: { model.value = Int($0.translation.width) })
            Meter(model: ticker)
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

/// Emit the button's "clicked" signal now.
private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

/// Like `spin`, for views in a window: waits up to 5 s for `condition`,
/// then a little longer for rebuilds that shouldn't come.
private func settle(until condition: () -> Bool = { true }) {
    func iterate() { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    let limit = Date().addingTimeInterval(5)
    while !condition(), Date() < limit { iterate() }
    let end = Date().addingTimeInterval(0.05)
    while Date() < end { iterate() }
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

private func find(_ name: String, in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) { if found == nil, typeName($0) == name { found = $0 } }
    return found
}

private func labels(in root: Widget) -> [String] {
    var result: [String] = []
    walk(root) {
        if gtk_swift_is_label($0) != 0, let text = gtk_label_get_text(OpaquePointer($0)) {
            result.append(String(cString: text))
        }
    }
    return result
}

private func buttonLabels(in root: Widget) -> [String] {
    var result: [String] = []
    walk(root) {
        if typeName($0) == "GtkButton",
           let text = gtk_button_get_label(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkButton.self)) {
            result.append(String(cString: text))
        }
    }
    return result
}

private func dragGesture(in root: Widget) -> gpointer? { dragGestures(in: root).first }

private func dragGestures(in root: Widget) -> [gpointer] {
    var found: [gpointer] = []
    walk(root) { widget in
        guard let list = gtk_widget_observe_controllers(widget) else { return }
        defer { g_object_unref(gpointer(list)) }
        for i in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, i) else { continue }
            defer { g_object_unref(item) }
            if g_object_get_data(item.assumingMemoryBound(to: GObject.self), "gtk-swift-drag-state") != nil {
                found.append(item)
            }
        }
    }
    return found
}

/// Emit a GtkGesture signal ("begin"/"end"/"cancel") or a GtkGestureDrag one.
private func emit(_ signal: String, on gesture: gpointer, _ args: Double...) {
    let type = gtk_gesture_drag_get_type()
    let id = g_signal_lookup(signal, type)
    XCTAssertNotEqual(id, 0, "no signal \(signal)")
    var query = GSignalQuery()
    g_signal_query(id, &query)
    var values = [GValue](repeating: GValue(), count: 1 + Int(query.n_params))
    values.withUnsafeMutableBufferPointer { v in
        g_value_init(&v[0], type)
        g_value_set_object(&v[0], gesture)
        for i in 0..<Int(query.n_params) {
            // Drop G_SIGNAL_TYPE_STATIC_SCOPE, the flag in the lowest bit.
            g_value_init(&v[i + 1], query.param_types[i] & ~GType(1))
            if i < args.count { g_value_set_double(&v[i + 1], args[i]) }
        }
        g_signal_emitv(v.baseAddress, id, 0, nil)
        for i in v.indices { g_value_unset(&v[i]) }
    }
}
