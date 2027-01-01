import XCTest
import CGTK
import CGTKBridge
@testable import SwiftOpenUI
@testable import BackendGTK4

/// `withAnimation` animates a view wherever it is, as long as it is the same
/// view after the change (#677).
final class GTK4InnerAnimationTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>

    private var windows: [UnsafeMutablePointer<GtkWindow>] = []
    private var animations: Bool?

    override func setUp() {
        super.setUp()
        guard gtk_init_check() != 0 else { return }
        animations = setAnimationsEnabled(true)
    }

    override func tearDown() {
        closeWindows()
        if let animations { _ = setAnimationsEnabled(animations) }
        super.tearDown()
    }

    /// The view that moves 100 to the right and fades from 1 to 0.2.
    private static func moving(_ n: Int, _ text: String = "moving") -> some View {
        Text(text).opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100)
    }

    // MARK: - Containers

    func testInStacks() throws {
        try checkAnimates("VStack") { n in VStack { Text("a"); Self.moving(n) } }
        try checkAnimates("HStack in VStack") { n in VStack { HStack { Self.moving(n); Text("a") }; Text("b") } }
        try checkAnimates("ZStack") { n in ZStack { Color.blue; Self.moving(n) } }
        try checkAnimates("Group") { n in VStack { Group { Text("a"); Self.moving(n) } } }
        try checkAnimates("padding") { n in VStack { Self.moving(n).padding().background(Color.blue) } }
        try checkAnimates("frame") { n in VStack { Self.moving(n).frame(width: 90, height: 40) } }
    }

    func testInForEach() throws {
        try checkAnimates("ForEach") { n in
            VStack { ForEach(["a", "moving", "b"], id: \.self) { Self.moving($0 == "moving" ? n : 0, $0) } }
        }
        try checkAnimates("moved", moves: true) { n in
            VStack { ForEach(n == 0 ? ["moving", "a", "b"] : ["a", "b", "moving"], id: \.self) { Self.moving($0 == "moving" ? n : 0, $0) } }
        }
        try checkAnimates("modifier of a ForEach") { n in
            VStack { ForEach(["moving", "a"], id: \.self) { Text($0) }.opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100) }
        }
    }

    func testInOtherContainers() throws {
        try checkAnimates("ScrollView") { n in ScrollView { VStack { Self.moving(n); Text("a") } } }
        try checkAnimates("LazyVStack") { n in ScrollView { LazyVStack { Self.moving(n); Text("a") } } }
        try checkAnimates("lazy ForEach") { n in
            ScrollView { LazyVStack { ForEach(["a", "moving"], id: \.self) { Self.moving($0 == "moving" ? n : 0, $0) } } }
        }
        try checkAnimates("List") { n in List { Text("a"); Self.moving(n) } }
        try checkAnimates("List of ForEach") { n in
            List { ForEach(["a", "moving"], id: \.self) { Self.moving($0 == "moving" ? n : 0, $0) } }
        }
        try checkAnimates("Form") { n in Form { Section("s") { Self.moving(n) } } }
        try checkAnimates("Grid") { n in Grid { GridRow { Text("a"); Self.moving(n) } } }
        try checkAnimates("GeometryReader") { n in GeometryReader { _ in VStack { Self.moving(n) } } }
        try checkAnimates("overlay") { n in Color.blue.overlay { Self.moving(n) } }
        try checkAnimates("Button") { n in VStack { Button(action: {}) { Self.moving(n) } } }
        try checkAnimates("NavigationStack") { n in NavigationStack { VStack { Self.moving(n) } } }
        try checkAnimates("TabView") { n in TabView { Tab("t") { VStack { Self.moving(n) } } } }
    }

    func testInAChildWithItsOwnState() throws {
        try checkAnimates("a value of the parent") { n in VStack { Child(n: n); Text("a") } }
        try checkAnimates("the child itself") { n in VStack { Plain().opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100); Text("a") } }
        try checkAnimates("its own state") { _ in VStack { OwnChild(); Text("a") } }
        try checkAnimates("a binding") { _ in VStack { BoundChild(n: number!); Text("a") } }
    }

    func testWithAnimationModifier() throws {
        try checkAnimates("a transition of its own") { n in VStack { Self.moving(n).animation(.linear(duration: 2)) } }
    }

    func testInASheet() throws {
        show(Changing { n in Text("a").sheet(isPresented: .constant(true)) { VStack { Self.moving(n) } } })
        settleWindows(atLeast: 0.5)
        XCTAssertEqual(try XCTUnwrap(shownAnywhere()), 1)
        change(to: 1, .linear(duration: 0.6))
        var samples: [Double] = []
        for _ in 0..<60 { settleWindows(atLeast: 0.01); shownAnywhere().map { samples.append($0) } }
        XCTAssertGreaterThan(samples.filter { 0.25...0.95 ~= $0 }.count, 2)
        settleWindows(atLeast: 0.4)
        XCTAssertEqual(try XCTUnwrap(shownAnywhere()), 0.2, accuracy: 0.01)
    }

    /// Rows that are built when the list scrolls back to them, after the
    /// rebuild.
    func testRowsFarDownALazyList() throws {
        func check(_ name: String, _ content: @escaping (Int) -> some View, line: UInt = #line,
                   change: () -> Void = { withAnimation(.linear(duration: 1)) { number?.wrappedValue = 1 } }) throws {
            defer { closeWindows() }
            show(Changing(content: content))
            settleWindows(atLeast: 0.3)
            let window = widgetPointer(try XCTUnwrap(windows.last))
            // A rebuild makes another one.
            func adjustment() throws -> UnsafeMutablePointer<GtkAdjustment> {
                let scrolled = try XCTUnwrap(descendant(of: window) { widget in typeName(widget) == "GtkScrolledWindow" })
                return try XCTUnwrap(gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled)))
            }
            gtk_adjustment_set_value(try adjustment(), gtk_adjustment_get_upper(try adjustment()) * 0.7)
            settleWindows(atLeast: 0.3)
            let top = gtk_adjustment_get_value(try adjustment())
            // A row in the middle of the window.
            let row = try XCTUnwrap(descendant(of: window) { widget in
                var zero = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
                return typeName(widget) == "GtkLabel" && gtk_widget_get_mapped(widget) != 0
                    && gtk_widget_compute_point(widget, window, &zero, &point) != 0 && 120...200 ~= point.y
            }, name, line: line)
            let text = String(cString: gtk_label_get_text(OpaquePointer(row)))
            XCTAssertGreaterThan(try XCTUnwrap(Int(text)), 1000)
            let start = try XCTUnwrap(shown(text)).x
            change()
            settleWindows(atLeast: 0.3)
            XCTAssertEqual(gtk_adjustment_get_value(try adjustment()), top, accuracy: 30, name, line: line)
            let now = try XCTUnwrap(shown(text), name, line: line)
            XCTAssertTrue(0.25...0.95 ~= now.opacity, "\(name): \(now)", line: line)
            XCTAssertEqual((now.x - start) / 100, (1 - now.opacity) / 0.8, accuracy: 0.02, name, line: line)
            settleWindows(atLeast: 1)
            XCTAssertEqual(try XCTUnwrap(shown(text)).x - start, 100, accuracy: 0.01, name, line: line)
        }
        let rows = Array(0..<2000)
        try check("LazyVStack") { n in ScrollView { LazyVStack { ForEach(rows, id: \.self) { Self.moving(n, "\($0)") } } } }
        try check("List") { n in List { ForEach(rows, id: \.self) { Self.moving(n, "\($0)") } } }
        try check("children with state") { n in List { ForEach(rows, id: \.self) { Child(n: n, own: "\($0)") } } }
        try check("rebuilt again before the rows are laid out", { n in
            List { ForEach(rows, id: \.self) { Self.moving(min(n, 1), "\($0)") }; Color.blue.frame(width: Double(n) + 5, height: 9) }
        }, change: {
            var host: GTKViewHost?
            _ = descendant(of: widgetPointer(windows[0])) { host = GTKViewHost.owner(ofContainer: $0); return host != nil }
            withAnimation(.linear(duration: 1)) { number?.wrappedValue = 1 }
            host?.rebuild()
            number?.wrappedValue = 2
            host?.rebuild()
        })
        var model = Model()
        let own = { withAnimation(.linear(duration: 1)) { model.n = 1 } }
        try check("a child's list, with the parent first", { [model] n in
            VStack { OwnList(around: n, model: model); Color.blue.frame(width: Double(n) + 5, height: 9) }
        }, change: { number?.wrappedValue = 1; own() })
        model = Model()
        try check("a child's list, after the parent's animation", { [model] n in
            VStack { OwnList(around: n, model: model); Color.blue.frame(width: Double(n) + 5, height: 9) }
        }, change: {
            withAnimation(.linear(duration: 0.1)) { number?.wrappedValue = 1 }
            settleWindows(atLeast: 0.3)
            own()
        })
    }

    func testScaleAndRotation() throws {
        show(Changing { n in VStack { Text("moving").scaleEffect(n == 0 ? 1 : 3); Text("turning").rotationEffect(.degrees(n == 0 ? 0 : 90)) } })
        settleWindows(atLeast: 0.3)
        let window = widgetPointer(try XCTUnwrap(windows.last))
        /// The scale across, and the angle.
        func look() throws -> (Double, Double) {
            func edge(_ text: String) throws -> (Double, Double) {
                let label = try XCTUnwrap(find(text, in: window))
                var (from, to) = (graphene_point_t(x: 0, y: 0), graphene_point_t(x: 10, y: 0)), a = graphene_point_t(), b = graphene_point_t()
                _ = gtk_widget_compute_point(label, window, &from, &a)
                _ = gtk_widget_compute_point(label, window, &to, &b)
                return (Double(b.x - a.x) / 10, Double(b.y - a.y) / 10)
            }
            let turned = try edge("turning")
            return (try edge("moving").0, atan2(turned.1, turned.0) * 180 / .pi)
        }
        change(to: 1, .linear(duration: 1))
        settleWindows(atLeast: 0.3)
        let (scale, angle) = try look()
        XCTAssertTrue(1.1...2.9 ~= scale, "\(scale)")
        XCTAssertEqual((scale - 1) / 2, angle / 90, accuracy: 0.01)
        settleWindows(atLeast: 1)
        let end = try look()
        XCTAssertEqual(end.0, 3, accuracy: 0.001)
        XCTAssertEqual(end.1, 90, accuracy: 0.01)
    }

    /// Type-erased views in each other, with the same path and type.
    func testErasedViews() throws {
        try checkAnimates("erased") { n in
            AnyView(VStack { AnyView(Text("moving")).offset(x: n == 0 ? 0 : 50).opacity(n == 0 ? 1 : 0.2) }).offset(x: n == 0 ? 0 : 50).opacity(1)
        }
    }

    /// A child's animation counts when the parent rebuilds it first, for a
    /// change without one.
    func testAParentThatRebuildsFirst() throws {
        try checkAnimates("the child's animation", before: { number?.wrappedValue = 1 }) { n in
            VStack { OwnChild(); Color.blue.frame(width: Double(n) + 5, height: 9) }
        }
    }

    // MARK: - Not animated

    func testAnotherViewIsInItsPlaceAtOnce() throws {
        try checkJumps("no animation", animation: nil) { n in VStack { Self.moving(n) } }
        try checkJumps("another branch") { n in VStack { if n == 0 { Self.moving(0) } else { Self.moving(1) } } }
        try checkJumps("another id") { n in VStack { Self.moving(n).id(n) } }
        try checkJumps("another element") { n in
            VStack { ForEach([n], id: \.self) { _ in Self.moving(n) } }
        }
        try checkJumps("more modifiers") { n in
            VStack { if n == 0 { Text("moving").offset(x: 0) } else { Text("moving").offset(x: 100).opacity(0.2) } }
        }
        try checkJumps("two of one identity") { n in
            VStack { ForEach([1, 1], id: \.self) { _ in Self.moving(n) } }
        }
    }

    func testAnElementThatIsAddedIsInItsPlaceAtOnce() throws {
        show(Changing { n in
            VStack { ForEach(n == 0 ? ["a"] : ["moving", "a"], id: \.self) { Self.moving(n, $0) } }
        })
        settleWindows(atLeast: 0.3)
        change(to: 1, .linear(duration: 2))
        settleWindows(atLeast: 0.1)
        XCTAssertEqual(try XCTUnwrap(shown()).opacity, 0.2, accuracy: 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(shown("a")).opacity, 0.3, "the other one is on its way")
    }

    // MARK: - In the middle of an animation

    /// A rebuild for another reason, of the host or of one around it, doesn't
    /// end or restart an animation.
    func testARebuildForAnotherReason() throws {
        func check(_ name: String, _ content: @escaping (Int) -> some View, line: UInt = #line) throws {
            defer { closeWindows() }
            show(Changing(content: content))
            settleWindows(atLeast: 0.3)
            let start = try XCTUnwrap(shown()).x
            change(to: 1, .linear(duration: 0.8))
            let began = Date()
            settleWindows(atLeast: 0.2)
            // Kept, so that its address isn't used again.
            let widget = try XCTUnwrap(find("moving", in: widgetPointer(try XCTUnwrap(windows.last))), line: line)
            g_object_ref(gpointer(widget))
            defer { g_object_unref(gpointer(widget)) }
            for n in 2...5 {
                change(to: n, nil)
                settleWindows(atLeast: 0.05)
                let passed = Date().timeIntervalSince(began) / 0.8
                let now = try XCTUnwrap(shown(), line: line)
                XCTAssertEqual((1 - now.opacity) / 0.8, (now.x - start) / 100, accuracy: 0.02, name, line: line)
                // A frame is at most a little old, or early, as it is for when it is shown.
                XCTAssertTrue(passed - 0.25...passed + 0.05 ~= (now.x - start) / 100 || passed > 1,
                              "\(name): \(now) after \(passed)", line: line)
            }
            XCTAssertNotEqual(widget, find("moving", in: widgetPointer(try XCTUnwrap(windows.last))), "rebuilt", line: line)
            settleWindows(atLeast: 0.8)
            XCTAssertEqual(try XCTUnwrap(shown()).x - start, 100, accuracy: 0.01, name, line: line)
        }
        // A new frame makes it a full rebuild.
        try check("its host") { n in VStack { Self.moving(min(n, 1)); Color.blue.frame(width: Double(n) + 5, height: 9) } }
        try check("one around it") { n in VStack { Child(n: min(n, 1)); Color.blue.frame(width: Double(n) + 5, height: 9) } }
    }

    /// An effect around a child with a host stays on its widget when the child
    /// rebuilds.
    func testAChildThatRebuildsInsideAnAnimation() throws {
        show(Changing { n in VStack { OwnText().opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100) } })
        settleWindows(atLeast: 0.3)
        let start = try XCTUnwrap(shown()).x
        change(to: 1, .linear(duration: 2))
        var last = start
        for n in 1...6 {
            settleWindows(atLeast: 0.05)
            ownNumber?.wrappedValue = n
            settleWindows(atLeast: 0.02)
            let now = try XCTUnwrap(shown())
            XCTAssertTrue(last...start + 100 ~= now.x, "\(now.x) after \(last)")
            last = now.x
        }
        XCTAssertTrue(start + 10...start + 99.9 ~= last, "\(last - start)")
        settleWindows(atLeast: 2)
        XCTAssertEqual(try XCTUnwrap(shown()).x - start, 100, accuracy: 0.01)
    }

    /// Each effect has animations of its own: the end of one's doesn't end
    /// another's.
    func testEffectsThatChangeAtDifferentTimes() throws {
        show(Changing { n in
            VStack { Text("moving").offset(x: n == 0 ? 0 : 100).scaleEffect(1).offset(x: n < 2 ? 0 : 50).opacity(n < 3 ? 1 : 0.5) }
        })
        settleWindows(atLeast: 0.3)
        let start = try XCTUnwrap(shown()).x
        change(to: 1, .linear(duration: 1.5))
        settleWindows(atLeast: 0.1)
        change(to: 2, .linear(duration: 0.1))
        change(to: 3, .linear(duration: 0.1))
        settleWindows(atLeast: 0.3)
        let middle = try XCTUnwrap(shown())
        XCTAssertEqual(middle.opacity, 0.5, accuracy: 0.01)
        XCTAssertTrue(start + 55...start + 145 ~= middle.x, "\(middle.x - start)")
        settleWindows(atLeast: 1.5)
        XCTAssertEqual(try XCTUnwrap(shown()).x - start, 150, accuracy: 0.01)
    }

    /// A change back in the middle starts from where the view is.
    func testAChangeBack() throws {
        show(Changing { n in VStack { Text("a"); Self.moving(n) } })
        settleWindows(atLeast: 0.3)
        let start = try XCTUnwrap(shown()).x
        change(to: 1, .linear(duration: 1))
        settleWindows(atLeast: 0.4)
        let middle = try XCTUnwrap(shown()).x - start
        XCTAssertTrue(10...95 ~= middle, "\(middle)")
        change(to: 0, .linear(duration: 1))
        settleWindows(atLeast: 0.02)
        XCTAssertEqual(try XCTUnwrap(shown()).x - start, middle, accuracy: 20)
        settleWindows(atLeast: 1.2)
        let end = try XCTUnwrap(shown())
        XCTAssertEqual(end.x, start, accuracy: 0.01)
        XCTAssertEqual(end.opacity, 1)
    }

    func testWithAnimationsOff() throws {
        _ = setAnimationsEnabled(false)
        try checkJumps("off") { n in VStack { Self.moving(n) } }
    }

    // MARK: - Helpers

    private func change(to n: Int, _ animation: Animation?) {
        if let animation { withAnimation(animation) { number?.wrappedValue = n } } else { number?.wrappedValue = n }
    }

    private func checkJumps(_ name: String, animation: Animation? = .linear(duration: 2), line: UInt = #line,
                            @ViewBuilder _ view: @escaping (Int) -> some View) throws {
        defer { closeWindows() }
        show(Changing(content: view))
        settleWindows(atLeast: 0.3)
        let start = try XCTUnwrap(shown(), name, line: line)
        change(to: 1, animation)
        settleWindows(atLeast: 0.1)
        let now = try XCTUnwrap(shown(), name, line: line)
        XCTAssertEqual(now.x - start.x, 100, accuracy: 0.01, name, line: line)
        XCTAssertEqual(now.opacity, 0.2, accuracy: 0.01, name, line: line)
    }

    /// The opacity of the text "moving" in any window.
    private func shownAnywhere() -> Double? {
        guard let list = gtk_window_list_toplevels() else { return nil }
        defer { g_list_free(list) }
        var item: UnsafeMutablePointer<GList>? = list
        while let current = item {
            if let data = current.pointee.data,
               let label = find("moving", in: data.assumingMemoryBound(to: GtkWidget.self)) {
                var opacity = 1.0
                var widget: Widget? = label
                while let w = widget { opacity *= gtk_widget_get_opacity(w); widget = gtk_widget_get_parent(w) }
                return opacity
            }
            item = current.pointee.next
        }
        return nil
    }

    /// A change in `withAnimation` takes the text "moving" from its old place
    /// and opacity to the new ones, both as far at any time.
    private func checkAnimates(_ name: String, moves: Bool = false, before: () -> Void = {}, line: UInt = #line,
                               @ViewBuilder _ view: @escaping (Int) -> some View) throws {
        defer { closeWindows() }
        show(Changing(content: view))
        settleWindows(atLeast: 0.3)
        let start = try XCTUnwrap(shown(), name, line: line)
        XCTAssertEqual(start.opacity, 1, name, line: line)
        before()
        withAnimation(.linear(duration: 0.6)) { (ownNumber ?? number)?.wrappedValue = 1 }
        var samples: [(x: Double, opacity: Double)] = []
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            settleWindows(atLeast: 0.01)
            if let now = shown() { samples.append(now) }
        }
        let last = try XCTUnwrap(samples.last, name, line: line)
        XCTAssertEqual(last.x - start.x, 100, accuracy: moves ? 30 : 0.01, name, line: line)
        XCTAssertEqual(last.opacity, 0.2, accuracy: 0.01, name, line: line)
        let between = samples.filter { 0.25...0.95 ~= $0.opacity }
        XCTAssertGreaterThan(between.count, 2, "\(name) jumped", line: line)
        for sample in between {
            XCTAssertEqual((sample.x - last.x + 100) / 100, (1 - sample.opacity) / 0.8, accuracy: 0.02, name, line: line)
        }
        for (old, new) in zip(samples, samples.dropFirst()) {
            XCTAssertLessThanOrEqual(new.opacity, old.opacity, name, line: line)
        }
    }

    /// Where the text "moving" is in the window, and its opacity.
    private func shown(_ text: String = "moving") -> (x: Double, opacity: Double)? {
        guard let window = windows.last.map({ widgetPointer($0) }), let label = find(text, in: window) else { return nil }
        var zero = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
        guard gtk_widget_compute_point(label, window, &zero, &point) != 0 else { return nil }
        var opacity = 1.0
        var widget: Widget? = label
        while let current = widget, current != window {
            opacity *= gtk_widget_get_opacity(current)
            widget = gtk_widget_get_parent(current)
        }
        return (Double(point.x), opacity)
    }

    private func find(_ text: String, in widget: Widget) -> Widget? {
        descendant(of: widget) {
            typeName($0) == "GtkLabel" && gtk_widget_get_mapped($0) != 0
                && String(cString: gtk_label_get_text(OpaquePointer($0))) == text
        }
    }

    private func typeName(_ widget: Widget) -> String { String(cString: g_type_name(gtk_swift_get_widget_type(widget))) }

    private func descendant(of widget: Widget, where isIt: (Widget) -> Bool) -> Widget? {
        if isIt(widget) { return widget }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            if let found = descendant(of: current, where: isIt) { return found }
            child = gtk_widget_get_next_sibling(current)
        }
        return nil
    }

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 400, 300)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))), of: widgetPointer(window))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
    }

    private func closeWindows() {
        for window in windows { gtk_window_destroy(window) }
        windows = []
        number = nil
        ownNumber = nil
        settleWindows(atLeast: 0.02)
    }
}

nonisolated(unsafe) private var number: Binding<Int>?
nonisolated(unsafe) private var ownNumber: Binding<Int>?

private struct Changing<Content: View>: View {
    @State private var n = 0
    @ViewBuilder let content: (Int) -> Content
    var body: some View {
        let _ = number = $n
        content(n)
    }
}

private struct Child: View {
    let n: Int
    @State var own = "moving"
    var body: some View { VStack { Text(own).opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100) } }
}

private struct OwnChild: View {
    @State private var n = 0
    var body: some View {
        // The first one: a description is made from a copy, with its own state.
        let _ = ownNumber = ownNumber ?? $n
        VStack { Text("moving").opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100) }
    }
}

private final class Model: ObservableObject { @Published var n = 0 }

/// Moved by a model that only it reads.
private struct OwnList: View {
    let around: Int
    @ObservedObject var model: Model
    var body: some View {
        let n = model.n
        ScrollView {
            LazyVStack {
                ForEach(Array(0..<2000), id: \.self) { Text("\($0)").opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100) }
            }
        }
    }
}

private struct Plain: View {
    @State private var own = "moving"
    var body: some View { Text(own) }
}

private struct OwnText: View {
    @State private var n = 0
    var body: some View {
        let _ = ownNumber = ownNumber ?? $n
        HStack(spacing: 0) { Text("moving"); Color.blue.frame(width: 3, height: Double(n) + 3) }
    }
}

private struct BoundChild: View {
    @Binding var n: Int
    @State private var own = "moving"
    var body: some View { VStack { Text(own).opacity(n == 0 ? 1 : 0.2).offset(x: n == 0 ? 0 : 100) } }
}

private func setAnimationsEnabled(_ enabled: Bool) -> Bool? {
    guard gtk_is_initialized() != 0, let settings = gtk_settings_get_default() else { return nil }
    let object = UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self)
    var value = GValue()
    g_value_init(&value, GType(5 << 2)) // G_TYPE_BOOLEAN
    defer { g_value_unset(&value) }
    g_object_get_property(object, "gtk-enable-animations", &value)
    let previous = g_value_get_boolean(&value) != 0
    g_value_set_boolean(&value, enabled ? 1 : 0)
    g_object_set_property(object, "gtk-enable-animations", &value)
    return previous
}
