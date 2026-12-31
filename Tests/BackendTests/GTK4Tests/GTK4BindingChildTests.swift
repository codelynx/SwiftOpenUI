import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A child host that reads its parent's state through a @Binding follows it,
/// though the parent's own body reads only other state: only the parent's
/// host is told of the change.
final class GTK4BindingChildTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        bodies = 0
        value = nil
        late = nil
        other = nil
    }

    func testStatelessChildText() throws { try assertFollows { PlainText(value: $0) } }
    func testStatefulChildText() throws { try assertFollows { StatefulText(value: $0) } }
    /// A view more or less can't be updated in place.
    func testStatefulChildRows() throws { try assertFollows { StatefulRows(value: $0) } }
    func testStatefulGrandchildRows() throws { try assertFollows { Around(content: StatefulRows(value: $0)) } }
    func testStatefulChildRowsInAButton() throws {
        try assertFollows { value in Button(action: {}) { StatefulRows(value: value) } }
    }
    func testStatefulChildRowsInAGeometryReader() throws {
        try assertFollows { value in GeometryReader { _ in StatefulRows(value: value) } }
    }
    func testStatefulChildRowsInALazyStack() throws {
        try assertFollows { value in ScrollView { LazyVStack { ForEach(0..<1) { _ in StatefulRows(value: value) } } } }
    }
    func testStatefulChildSheet() throws { try assertFollows(from: 0, to: [1, 0, 1]) { SheetChild(value: $0) } }

    /// The child starts reading the value only later.
    func testChildThatStartsReadingLater() throws {
        try show(Declaring { LateRows(value: $0) })
        value?.wrappedValue = 1
        spin()
        late?.wrappedValue = true
        settle { self.texts().contains("value 1") }
        for n in 2...3 {
            value?.wrappedValue = n
            settle { self.texts().contains("value \(n)") }
            XCTAssertTrue(texts().contains("value \(n)"), "\(n): \(texts())")
        }
    }

    /// The same after the parent rebuilt, which restores the child's state.
    func testChildThatStartedReadingAfterAParentRebuild() throws {
        try show(Declaring { LateRows(value: $0) })
        late?.wrappedValue = true
        settle { self.texts().contains("value 0") }
        other?.wrappedValue = 1
        settle { self.texts().contains("extra") }
        XCTAssertTrue(texts().contains("extra") && texts().contains("value 0"), "\(texts())")
        for n in 1...3 {
            value?.wrappedValue = n
            settle { self.texts().contains("value \(n)") }
            XCTAssertTrue(texts().contains("value \(n)"), "\(n): \(texts())")
        }
    }

    /// A child that keeps rebuilding, with new stateful views in it each
    /// time, doesn't make the hosts around it remember more and more.
    func testRebuildingChildDoesNotGrowTheParentsReads() throws {
        let model = Ticks()
        let window = try show(Declaring { _ in Ticking(model: model) })
        let parent = try XCTUnwrap(GTKViewHost.owner(ofContainer: XCTUnwrap(gtk_window_get_child(windowPointer(window)))))
        var counts: [Int] = []
        for n in 1...20 {
            model.value = n
            settle { self.texts().contains("tick \(n)") }
            XCTAssertTrue(texts().contains("tick \(n)"))
            counts.append(try XCTUnwrap(parent.lastReadSet).count)
        }
        XCTAssertEqual(Set(counts).count, 1, "\(counts)")
    }

    /// A drag in the child changes the parent's state on every move, and goes
    /// on: neither host replaces the dragged view.
    func testDragInABoundChildGoesOn() throws {
        let window = try show(Declaring { DragChild(value: $0) })
        let gesture = try XCTUnwrap(dragGesture(in: window))
        emit("begin", on: gesture)
        for n in 1...6 {
            emit("drag-update", on: gesture, Double(n), 0)
            settle { self.texts().contains("value \(n)") }
            spin()
            XCTAssertTrue(texts().contains("value \(n)"), "\(n): \(texts())")
            guard dragGesture(in: window) == gesture else { return XCTFail("drag cancelled at \(n)") }
        }
        emit("end", on: gesture)
        spin()
    }

    /// An object only the parent observes, read by the child.
    func testObservedObject() throws {
        let object = Shared()
        try show(Observing(object: object))
        for n in 1...3 {
            object.count = n
            settle { self.texts().filter { $0.hasPrefix("row") }.count == n }
            XCTAssertEqual(texts().filter { $0.hasPrefix("row") }.count, n, "\(texts())")
        }
    }

    /// A change nobody reads rebuilds nothing.
    func testUnreadChangeRebuildsNothing() throws {
        try show(Declaring { _ in OwnState() })
        let before = bodies
        value?.wrappedValue = 5
        spin()
        // One more evaluation, to describe the body for an in-place update.
        XCTAssertLessThanOrEqual(bodies, before + 1)
    }

    private func assertFollows<V: View>(from start: Int = 0, to values: [Int] = [1, 3, 2], line: UInt = #line,
                                        @ViewBuilder _ child: @escaping (Binding<Int>) -> V) throws {
        try show(Declaring(child: child))
        for n in values {
            try XCTUnwrap(value, line: line).wrappedValue = n
            let done = { self.texts().contains("value \(n)") }
            settle(until: done)
            XCTAssertTrue(done(), "stale at \(n): \(texts())", line: line)
        }
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> UnsafeMutablePointer<GtkWidget> {
        guard gtk_is_initialized() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        let window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 300, 300)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        addTeardownBlock { for w in self.toplevels() { gtk_window_destroy(windowPointer(w)) } }
        spin()
        return window
    }

    private func toplevels() -> [UnsafeMutablePointer<GtkWidget>] {
        guard let list = gtk_window_get_toplevels() else { return [] }
        return (0..<g_list_model_get_n_items(list)).compactMap { i in
            guard let raw = g_list_model_get_item(list, i) else { return nil }
            defer { g_object_unref(raw) }
            return raw.assumingMemoryBound(to: GtkWidget.self)
        }
    }

    private func texts() -> [String] {
        func walk(_ widget: UnsafeMutablePointer<GtkWidget>) -> [String] {
            var found: [String] = []
            if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
                found.append(String(cString: text))
            }
            var child = gtk_widget_get_first_child(widget)
            while let c = child { found += walk(c); child = gtk_widget_get_next_sibling(c) }
            return found
        }
        return toplevels().flatMap(walk)
    }

    private func spin() { let end = Date().addingTimeInterval(0.1); settle { Date() > end } }

    private func settle(until condition: () -> Bool) {
        let limit = Date().addingTimeInterval(2)
        while !condition(), Date() < limit { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    }
}

nonisolated(unsafe) private var bodies = 0
nonisolated(unsafe) private var value: Binding<Int>?
nonisolated(unsafe) private var late: Binding<Bool>?
nonisolated(unsafe) private var other: Binding<Int>?

private struct Declaring<V: View>: View {
    @ViewBuilder let child: (Binding<Int>) -> V
    @SwiftOpenUI.State private var number = 0
    @SwiftOpenUI.State private var extra = 0
    init(@ViewBuilder child: @escaping (Binding<Int>) -> V) { self.child = child }
    var body: some View {
        bodies += 1
        if value == nil { value = $number }
        if other == nil { other = $extra }
        return VStack { if extra > 0 { Text("extra") }; child($number) }
    }
}

private struct PlainText: View {
    @Binding var value: Int
    var body: some View { Text("value \(value)") }
}

private struct StatefulText: View {
    @Binding var value: Int
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("value \(value)") }
}

private struct StatefulRows: View {
    @Binding var value: Int
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        VStack { ForEach(0..<value) { Text("row \($0)") }; Text("value \(value)") }
    }
}

private struct Around<V: View>: View {
    let content: V
    @SwiftOpenUI.State private var unused = 0
    var body: some View { VStack { Text("around \(unused)"); content } }
}

private struct SheetChild: View {
    @Binding var value: Int
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        // "value 0" when closed; the sheet says "value 1".
        VStack { Text("anchor"); if value == 0 { Text("value 0") } }
            .sheet(isPresented: Binding(get: { value == 1 }, set: { value = $0 ? 1 : 0 })) { Text("value 1") }
    }
}

private struct LateRows: View {
    @Binding var value: Int
    @SwiftOpenUI.State private var reads = false
    var body: some View {
        if late == nil { late = $reads }
        return VStack { if reads { ForEach(0..<value) { Text("row \($0)") }; Text("value \(value)") } else { Text("not yet") } }
    }
}

private struct OwnState: View {
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("own \(unused)") }
}

private final class Shared: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var count = 0
    @SwiftOpenUI.Published var title = "t"
}

private struct Observing: View {
    @SwiftOpenUI.ObservedObject var object: Shared
    var body: some View { VStack { Text(object.title); CountRows(object: object) } }
}

/// Doesn't observe the object itself.
private struct CountRows: View {
    let object: Shared
    @SwiftOpenUI.State private var unused = 0
    var body: some View { VStack { ForEach(0..<object.count) { Text("row \($0)") }; Text("end") } }
}

@Observable private final class Ticks: @unchecked Sendable { var value = 0 }

private struct Ticking: View {
    let model: Ticks
    @SwiftOpenUI.State private var unused = 0
    var body: some View { VStack { Text("tick \(model.value)"); OwnState(); OwnState() } }
}

private struct DragChild: View {
    @Binding var value: Int
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        let v = value
        return VStack {
            Canvas { ctx, size in
                ctx.rectangle(x: 0, y: 0, width: Double(v), height: Double(size.height))
                ctx.fill()
            }
            .frame(width: 200, height: 40)
            .onDrag(minimumDistance: 0, onChanged: { value = Int($0.translation.width) })
            Text("value \(v)")
        }
    }
}

private typealias Widget = UnsafeMutablePointer<GtkWidget>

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

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}
