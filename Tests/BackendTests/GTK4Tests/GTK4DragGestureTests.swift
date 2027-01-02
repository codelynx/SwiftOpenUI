import XCTest
import CGTK
import CGTKBridge
import Observation
@testable import SwiftOpenUI
@testable import BackendGTK4

private typealias Widget = UnsafeMutablePointer<GtkWidget>

/// Drags with SwiftUI's rules (docs/proposals/canvas-gradients-drag-gesture.md).
/// A press goes to the widget GTK picks and those around it, as GTK gives it;
/// the moves and the release come from the window.
final class GTK4DragGestureTests: XCTestCase {
    private var window: Widget!

    override func setUpWithError() throws {
        guard gtk_is_initialized() != 0 || gtk_init_check() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        calls = []
    }

    override func tearDown() {
        GTKDragEvents.end()
        gtkPointerPressed = false
        if let window { gtk_window_destroy(windowPointer(window)) }
        window = nil
        settleWindows(atLeast: 0)
        super.tearDown()
    }

    private func show(_ view: some View) {
        window = gtk_window_new()!
        gtk_window_set_default_size(windowPointer(window), 400, 300)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        settleWindows(atLeast: 0.05)
    }

    private func press(_ x: Double, _ y: Double) {
        GTKDragEvents.start(at: (x, y), in: window)
        var node = gtk_widget_pick(window, x, y, GTK_PICK_DEFAULT)
        while let widget = node {
            node = gtk_widget_get_parent(widget)
            if let target = GTKDragTarget.on(widget) { GTKDragEvents.reach(target) }
        }
    }

    private func move(_ x: Double, _ y: Double) {
        GTKDragEvents.move(to: (x, y))
        settleWindows(atLeast: 0)
    }

    @discardableResult
    private func release(_ x: Double, _ y: Double) -> Bool {
        defer { settleWindows(atLeast: 0) }
        return GTKDragEvents.release(at: (x, y))
    }

    /// Where the middle of the first widget that `isIt` is, in the window.
    private func middle(_ isIt: (Widget) -> Bool) throws -> (x: Double, y: Double) {
        let widget = try XCTUnwrap(all().first(where: isIt))
        var bounds = graphene_rect_t()
        XCTAssertNotEqual(gtk_widget_compute_bounds(widget, window, &bounds), 0)
        return (Double(bounds.origin.x + bounds.size.width / 2), Double(bounds.origin.y + bounds.size.height / 2))
    }

    private func all() -> [Widget] {
        func inside(_ widget: Widget) -> [Widget] {
            var found = [widget], child = gtk_widget_get_first_child(widget)
            while let c = child { found += inside(c); child = gtk_widget_get_next_sibling(c) }
            return found
        }
        return inside(window)
    }

    private func text(_ widget: Widget) -> String? {
        gtk_swift_is_label(widget) != 0 ? gtk_label_get_text(OpaquePointer(widget)).map { String(cString: $0) } : nil
    }
    private func texts() -> [String] { all().compactMap(text) }
    private func isCanvas(_ widget: Widget) -> Bool { gtkTestWidgetTypeName(widget) == "GtkDrawingArea" }

    // MARK: - Redraws

    /// The text and the Canvas change at every step, and a child comes and
    /// goes: the drag goes on, the newest handlers are called, and the
    /// window shows each step during the drag.
    func testTheDragGoesOnWhileTheViewRedraws() throws {
        let model = Model()
        for (name, view) in [("@State", AnyView(WithState())), ("@Observable", AnyView(WithModel(model: model)))] {
            calls = []
            show(view)
            let (x, y) = try middle(isCanvas)
            // Held, so a new widget can't reuse its address.
            var canvases = [try XCTUnwrap(all().first(where: isCanvas))]
            g_object_ref(gpointer(canvases[0]))
            defer { canvases.forEach { g_object_unref(gpointer($0)) } }
            press(x, y)
            settleWindows(atLeast: 0)
            for step in 1...6 {
                move(x + Double(step * 10), y)
                XCTAssertTrue(texts().contains("moved \(step * 10)"), "\(name), step \(step): \(texts())")
                XCTAssertEqual(texts().contains("child"), (2...4).contains(step), "\(name), step \(step)")
                XCTAssertEqual(drawn, step * 10, "\(name), step \(step): the canvas")
                XCTAssertEqual(calls.last, "changed \(step * 10) by \((step - 1) * 10)", "\(name): the newest handler")
                let now = try XCTUnwrap(all().first(where: isCanvas))
                if now != canvases.last { canvases.append(now); g_object_ref(gpointer(now)) }
            }
            // The child came and went, each with new widgets.
            XCTAssertGreaterThanOrEqual(canvases.count, 3, name)
            release(x + 60, y)
            XCTAssertEqual(calls.filter { $0.hasPrefix("ended") }, ["ended 60 by 60"], name)
            gtk_window_destroy(windowPointer(window))
            window = nil
        }
    }

    /// A press that moves the focus holds full rebuilds until the release,
    /// so a pressed button keeps its click. Once a drag has the press, the
    /// window shows each step.
    func testTheDragRedrawsAfterAPressThatMovedTheFocus() throws {
        show(WithFocus())
        let (x, y) = try middle(isCanvas)
        gtkPointerPressed = true
        gtk_widget_grab_focus(try XCTUnwrap(all().first { gtkTestWidgetTypeName($0) == "GtkEntry" || gtkTestWidgetTypeName($0) == "GtkText" }))
        settleWindows(atLeast: 0)
        press(x, y)
        move(x + 30, y)
        XCTAssertTrue(texts().contains("child"), "\(texts())")
        XCTAssertTrue(texts().contains("moved 30"), "\(texts())")
    }

    /// In a sheet's content, a drag of the presenter's state.
    func testTheDragGoesOnWhenItsContentIsReplaced() throws {
        let model = Model()
        show(Replacing(model: model))
        let (x, y) = try middle(isCanvas)
        press(x, y)
        for step in 1...5 {
            move(x + Double(step * 10), y)
            XCTAssertTrue(texts().contains("moved \(step * 10)"), "\(texts())")
        }
        release(x + 50, y)
        XCTAssertEqual(calls.last, "ended 50 by 50")
    }

    func testTheDragGoesOnWhenItsViewGoes() throws {
        show(Leaving())
        let (x, y) = try middle { text($0) == "pad" }
        press(x, y)
        move(x + 20, y)
        XCTAssertFalse(texts().contains("pad"))
        move(x + 30, y)
        release(x + 30, y)
        XCTAssertEqual(calls, ["changed 0", "changed 20", "changed 30", "ended 30"])
    }

    /// Values stay in the coordinates the view had at the press.
    func testTheViewMovesDuringTheDrag() throws {
        show(Moving())
        let (x, y) = try middle { text($0) == "pad" }
        press(x, y)
        let first = try XCTUnwrap(locations.last)
        move(x + 20, y)
        move(x + 21, y)
        XCTAssertEqual(try XCTUnwrap(locations.last).x - first.x, 21, accuracy: 0.01)
    }

    /// Nothing a view with a drag kept stays when the view goes.
    func testTheViewOfADragIsFreed() {
        weak var model: Model?
        do {
            let new = Model()
            model = new
            show(WithModel(model: new))
        }
        XCTAssertNotNil(model)
        gtk_window_destroy(windowPointer(window))
        window = nil
        settleWindows(atLeast: 0.1)
        XCTAssertNil(model)
    }

    /// A rebuild between press and release would take the tap's gesture, and
    /// with it the click. It waits for the release, or for a drag.
    func testARebuildWaitsForAClickInsideADrag() throws {
        for isDrag in [false, true] {
            calls = []
            let model = Model()
            show(Tappable(model: model))
            let (x, y) = try middle { text($0) == "tap" }
            press(x, y)
            click("pressed", x, y)
            model.moved = 30
            settleWindows(atLeast: 0.05)
            XCTAssertFalse(texts().contains("child"), "rebuilt during the press")
            if isDrag {
                move(x + 20, y)
                settleWindows(atLeast: 0)
                XCTAssertTrue(texts().contains("child"), "the drag shows it")
            }
            // One event for both, so no idle callback runs between them.
            GTKDragEvents.release(at: (x + (isDrag ? 20 : 0), y))
            click("released", x, y)
            settleWindows(atLeast: 0.05)
            XCTAssertTrue(texts().contains("child"))
            XCTAssertEqual(calls, isDrag ? ["changed 0", "changed 20", "ended 20"] : ["tap"])
            gtk_window_destroy(windowPointer(window))
            window = nil
        }
    }

    /// Send `signal` of the click gestures at a point, as GTK does.
    private func click(_ signal: String, _ x: Double, _ y: Double) {
        var node = gtk_widget_pick(window, x, y, GTK_PICK_DEFAULT)
        while let widget = node {
            node = gtk_widget_get_parent(widget)
            let controllers = gtk_widget_observe_controllers(widget)
            for index in 0..<g_list_model_get_n_items(controllers) {
                let controller = g_list_model_get_item(controllers, index)!
                if g_type_check_instance_is_a(controller.assumingMemoryBound(to: GTypeInstance.self), gtk_gesture_click_get_type()) != 0 {
                    var values = [GValue](repeating: GValue(), count: 4)
                    g_value_init(&values[0], gtk_gesture_click_get_type())
                    g_value_set_object(&values[0], controller)
                    g_value_init(&values[1], GType(6 << 2)) // G_TYPE_INT
                    g_value_set_int(&values[1], 1)
                    for (i, v) in [(2, x), (3, y)] {
                        g_value_init(&values[i], GType(15 << 2)) // G_TYPE_DOUBLE
                        g_value_set_double(&values[i], v)
                    }
                    g_signal_emitv(values, g_signal_lookup(signal, gtk_gesture_click_get_type()), 0, nil)
                    for i in values.indices { g_value_unset(&values[i]) }
                }
                g_object_unref(controller)
            }
            g_object_unref(gpointer(controllers))
        }
    }

    func testClosingTheWindowEndsTheDrag() {
        show(Pad())
        press(200, 150)
        gtk_window_destroy(windowPointer(window))
        window = nil
        settleWindows(atLeast: 0)
        XCTAssertNil(GTKDragEvents.press)
        XCTAssertEqual(calls, ["changed 0"])
    }

    // MARK: - In a window

    func testLocationsAreInTheViewsCoordinates() {
        show(VStack { Pad().padding(.leading, 30).padding(.top, 20) })
        var origin = graphene_point_t(), zero = graphene_point_t()
        let pad = all().first { GTKDragTarget.on($0) != nil }!
        _ = gtk_widget_compute_point(pad, window, &zero, &origin)
        press(Double(origin.x) + 7, Double(origin.y) + 9)
        XCTAssertEqual(locations.last?.x ?? 0, 7, accuracy: 0.01)
        XCTAssertEqual(locations.last?.y ?? 0, 9, accuracy: 0.01)
        move(Double(origin.x) - 40, Double(origin.y) - 50)
        XCTAssertEqual(locations.last?.x ?? 0, -40, accuracy: 0.01)
        XCTAssertEqual(locations.last?.y ?? 0, -50, accuracy: 0.01)
    }

    /// A view drawn at twice its size reports its own points.
    func testAScaledView() {
        show(Pad().scaleEffect(2))
        press(200, 150)
        move(220, 150)
        XCTAssertEqual(calls, ["changed 0", "changed 10"])
    }

    func testAClickOnAButtonInside() throws {
        show(Pad(inside: AnyView(Button("button") {})))
        let (x, y) = try middle { gtkTestWidgetTypeName($0) == "GtkButton" }
        press(x, y)
        move(x + 4, y)
        XCTAssertFalse(release(x + 4, y), "the button's click")
        XCTAssertEqual(calls, [])
        press(x, y)
        move(x + 5, y)
        XCTAssertTrue(release(x + 5, y))
        XCTAssertEqual(calls, ["changed 0", "changed 5", "ended 5"])
    }

    func testAClickOnATapInside() throws {
        show(Pad(inside: AnyView(Text("tap").onTapGesture {})))
        let (x, y) = try middle { text($0) == "tap" }
        press(x, y)
        XCTAssertFalse(release(x + 4, y), "the tap's click")
        XCTAssertEqual(calls, [])
        // On the drag's own widget too.
        gtk_window_destroy(windowPointer(window))
        show(Text("both").onTapGesture {}.gesture(reporting(0)))
        let both = try middle { text($0) == "both" }
        press(both.x, both.y)
        XCTAssertFalse(release(both.x, both.y))
        XCTAssertEqual(calls, [])
    }

    func testATapAroundLosesTheClick() throws {
        show(Text("both").gesture(reporting(0)).onTapGesture { calls.append("tap") })
        let (x, y) = try middle { text($0) == "both" }
        press(x, y)
        click("pressed", x, y)
        XCTAssertTrue(GTKDragEvents.release(at: (x, y)))
        click("released", x, y)
        XCTAssertEqual(calls, ["changed 0", "ended 0"])
    }

    /// They take the whole press.
    func testASliderOrFieldInside() throws {
        for control in [AnyView(Slider(value: .constant(0.5)).frame(width: 100)), AnyView(TextField("", text: .constant("text")).frame(width: 100))] {
            show(Pad(inside: control))
            let (x, y) = try middle { ["GtkScale", "GtkText", "GtkEntry"].contains(gtkTestWidgetTypeName($0)) }
            press(x, y)
            move(x + 30, y)
            XCTAssertFalse(release(x + 30, y))
            XCTAssertEqual(calls, [])
            gtk_window_destroy(windowPointer(window))
            window = nil
        }
    }

    func testTheInnermostDragGoesFirst() throws {
        show(Text("in").gesture(reporting(0, "in ")).padding(20).gesture(reporting(0, "out ")))
        let (x, y) = try middle { text($0) == "in" }
        press(x, y)
        move(x + 20, y)
        release(x + 20, y)
        XCTAssertEqual(calls, ["in changed 0", "in changed 20", "in ended 20"])
        calls = []
        gtk_window_destroy(windowPointer(window))
        // On one widget.
        show(Text("in").gesture(reporting(10, "in ")).gesture(reporting(0, "out ")))
        let same = try middle { text($0) == "in" }
        press(same.x, same.y)
        release(same.x, same.y)
        XCTAssertEqual(calls, ["out changed 0", "out ended 0"])
    }

    /// Two drags that only an AnyView separates are two places: each keeps
    /// its own handlers in a full rebuild, which an AnyView always takes. Two
    /// without one keep theirs in an update in place.
    func testNestedDragsKeepTheirHandlers() throws {
        for full in [true, false] {
            calls = []
            show(Nested(full: full))
            let (x, y) = try middle { text($0) == "in" }
            let label = try XCTUnwrap(all().first { text($0) == "in" })
            g_object_ref(gpointer(label)) // so a new widget can't reuse its address
            defer { g_object_unref(gpointer(label)) }
            press(x, y)
            settleWindows(atLeast: 0)
            for step in 1...4 { move(x + Double(step * 10), y) }
            XCTAssertEqual(all().contains(label), !full, "full: \(full)")
            release(x + 40, y)
            XCTAssertEqual(calls, ["in 0 by 0", "in 10 by 1", "in 20 by 2", "in 30 by 3", "in 40 by 4", "in ended by 5"],
                           "full: \(full)")
            gtk_window_destroy(windowPointer(window))
            window = nil
        }
    }

    func testDisabled() {
        show(Pad().disabled(true))
        press(200, 150)
        move(230, 150)
        release(230, 150)
        XCTAssertEqual(calls, [])
    }

    /// `.onDrag` has the same rules.
    func testOnDrag() {
        show(Color.gray.onDrag(minimumDistance: 0, onChanged: { calls.append("changed \(Int($0.width))") },
                               onEnded: { calls.append("ended \(Int($0.width))") }))
        press(200, 150)
        release(200, 150)
        XCTAssertEqual(calls, ["changed 0", "ended 0"])
    }
}

// MARK: - Fixtures

nonisolated(unsafe) private var calls: [String] = []
nonisolated(unsafe) private var locations: [CGPoint] = []
/// What the last Canvas drawn showed.
nonisolated(unsafe) private var drawn = -1

private func reporting(_ distance: CGFloat, _ name: String = "") -> DragGesture {
    DragGesture(minimumDistance: distance)
        .onChanged { calls.append("\(name)changed \(Int($0.translation.width.rounded()))"); locations.append($0.location) }
        .onEnded { calls.append("\(name)ended \(Int($0.translation.width.rounded()))") }
}

@Observable private final class Model { var moved = 0 }

/// The handlers report the value they were rendered with.
private struct Shown: View {
    let moved: Int
    let set: (Int) -> Void
    var body: some View {
        VStack {
            Text("moved \(moved)")
            if (20...40).contains(moved) { Text("child") }
            Canvas { _, _ in drawn = moved }
                .frame(width: 100, height: 40)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged {
                        calls.append("changed \(Int($0.translation.width)) by \(moved)")
                        set(Int($0.translation.width))
                    }
                    .onEnded { calls.append("ended \(Int($0.translation.width)) by \(moved)") })
        }
    }
}

private struct WithState: View {
    @SwiftOpenUI.State private var moved = 0
    var body: some View { Shown(moved: moved) { moved = $0 } }
}

private struct WithModel: View {
    let model: Model
    var body: some View { Shown(moved: model.moved) { model.moved = $0 } }
}

private struct Nested: View {
    let full: Bool
    @SwiftOpenUI.State private var steps = 0
    private func drag(_ name: String) -> DragGesture {
        DragGesture(minimumDistance: 0)
            .onChanged { calls.append("\(name) \(Int($0.translation.width)) by \(steps)"); steps += 1 }
            .onEnded { _ in calls.append("\(name) ended by \(steps)") }
    }
    var body: some View {
        VStack {
            Text("steps \(steps)")
            if full, steps % 2 == 1 { Text("child") }
            if full {
                AnyView(AnyView(Text("in")).gesture(drag("in"))).gesture(drag("out"))
            } else {
                Text("in").gesture(drag("in")).gesture(drag("out"))
            }
        }
    }
}

private struct Tappable: View {
    let model: Model
    var body: some View {
        VStack {
            if model.moved > 0 { Text("child") }
            Text("tap").onTapGesture { calls.append("tap") }.padding(20).gesture(reporting(0))
        }
    }
}

private struct WithFocus: View {
    @SwiftOpenUI.State private var moved = 0
    @SwiftOpenUI.State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack {
            TextField("", text: $text).focused($focused)
            Text(focused ? "focused" : "not focused")
            Shown(moved: moved) { moved = $0 }
        }
    }
}

/// The content of a view with a state of its own, replaced from outside.
private struct Replacing: View {
    let model: Model
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        VStack { Inner(moved: model.moved) { model.moved = $0 } }
    }
    private struct Inner: View {
        let moved: Int
        let set: (Int) -> Void
        @SwiftOpenUI.State private var own = 0
        var body: some View { Shown(moved: moved, set: set) }
    }
}

private struct Leaving: View {
    @SwiftOpenUI.State private var moved = 0
    var body: some View {
        VStack {
            if moved < 20 {
                Text("pad").gesture(DragGesture(minimumDistance: 0)
                    .onChanged { calls.append("changed \(Int($0.translation.width))"); moved = Int($0.translation.width) }
                    .onEnded { calls.append("ended \(Int($0.translation.width))") })
            } else {
                Text("gone")
            }
        }
    }
}

private struct Moving: View {
    @SwiftOpenUI.State private var moved = 0
    var body: some View {
        VStack {
            if moved >= 20 { Color.gray.frame(width: 10, height: 60) }
            HStack {
                if moved >= 20 { Color.gray.frame(width: 70, height: 10) }
                Text("pad").gesture(DragGesture(minimumDistance: 0).onChanged {
                    locations.append($0.location)
                    moved = Int($0.translation.width)
                })
            }
        }
    }
}

private struct Pad: View {
    var inside = AnyView(EmptyView())
    var body: some View {
        ZStack { Color.gray; inside }.frame(width: 200, height: 120).gesture(reporting(0))
    }
}
