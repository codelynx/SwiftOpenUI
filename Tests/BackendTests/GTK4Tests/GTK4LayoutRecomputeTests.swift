#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Issue #62: a layout must follow a child that changes size in place. Each
/// case compares the positions after an in-place update with those of a fresh
/// render of the new state.
final class GTK4LayoutRecomputeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    func testHStackFollowsGrowingText() throws {
        try check { n in HStack { Text(word(n)); Text("END") } }
    }

    func testHStackFollowsShrinkingText() throws {
        try check(from: 1, to: 0) { n in HStack { Text(word(n)); Text("END") } }
    }

    func testZStackFollowsGrowingText() throws {
        try check { n in ZStack(alignment: .trailing) { Text(word(n)); Text("END") } }
    }

    func testFrameFollowsGrowingText() throws {
        try check { n in VStack { Text(word(n)).frame(width: 250, alignment: .trailing) } }
    }

    func testMinWidthFrameFollowsGrowingText() throws {
        try check { n in HStack { Text(word(n)).frame(minWidth: 50); Text("END") } }
    }

    func testNestedStacksFollowGrowingText() throws {
        try check { n in
            ZStack(alignment: .bottomTrailing) {
                HStack(alignment: .top) { Text(word(n)); VStack { Text("A"); Text("B") } }
                Text("END").padding(4)
            }
        }
    }

    func testWidthFillingFrameFollowsGrowingText() throws {
        try check { n in
            HStack { Text(word(n)).frame(maxWidth: .infinity, alignment: .trailing); Text("END") }
        }
    }

    func testWidthFillingFrameFollowsShrinkingHeight() throws {
        try check { n in
            VStack(spacing: 0) {
                Text(n == 0 ? "a\nb\nc" : "a").frame(maxWidth: .infinity)
                Text("END")
            }
        }
    }

    func testWidthFillingFrameWithMinHeightFollowsGrowingHeight() throws {
        try check { n in
            VStack(spacing: 0) {
                Text(n == 0 ? "a" : "a\nb\nc\nd").frame(maxWidth: .infinity, minHeight: 30)
                Text("END")
            }
        }
    }

    func testWidthFillingFrameWithMinHeightFollowsShrinkingHeight() throws {
        try check { n in
            VStack(spacing: 0) {
                Text(n == 0 ? "a\nb\nc\nd" : "a").frame(maxWidth: .infinity, minHeight: 30)
                Text("END")
            }
        }
    }

    /// Text that starts or stops overflowing a fixed frame, which clips it.
    func testFrameFollowsTextCrossingItsSize() throws {
        for (from, to) in [(1, 0), (0, 1)] {
            try check(from: from, to: to) { n in
                VStack { Text(word(n)).frame(width: 100, height: 40, alignment: .trailing) }
            }
            try check(from: from, to: to) { n in
                Button(action: {}) { Text(word(n)).frame(width: 100, height: 40, alignment: .trailing) }
            }
        }
    }

    /// Keyboard focus moving to a control a frame clips scrolls it into view,
    /// whether the frame clipped from the start or only after an update.
    func testFocusRevealsClippedControl() throws {
        for startsClipped in [true, false] {
            Probe.binding = nil
            // The text above the buttons grows in place, so the frame starts
            // clipping without being rebuilt.
            let view = Stateful(initial: startsClipped ? 1 : 0) { n in
                VStack(spacing: 8) {
                    Text(n == 0 ? "" : "a\nb\nc\nd\ne\nf\ng\nh")
                    Button("First") {}
                    Button("Second") {}
                    Button("Third") {}
                }
                .frame(width: 120, height: 160, alignment: .topLeading)
            }
            let content = widgetFromOpaque(gtkRenderView(view))
            let window = try presentedWindow(content)
            defer { gtk_window_destroy(windowPointer(window)); spin() }
            if !startsClipped {
                XCTAssertNil(frameWrapper(of: try XCTUnwrap(firstButton(in: content)), in: content),
                             "the frame doesn't clip before the update")
                // Focus inside the frame survives its slot changing.
                let focused = try XCTUnwrap(firstButton(in: content))
                _ = gtk_widget_grab_focus(focused)
                Probe.binding?.wrappedValue = 1
                // The frame clock lays the window out, then the slot changes
                // at idle.
                // Tab may come before the new viewport is laid out.
                waitUntil { descendant(of: content, typeName: "GtkViewport") != nil }
                XCTAssertNotNil(descendant(of: content, typeName: "GtkViewport"), "the frame clips")
                XCTAssertEqual(gtk_window_get_focus(windowPointer(window)), focused)
            }
            var found: [Widget] = []
            walk(content) {
                if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkButton" { found.append($0) }
            }
            XCTAssertEqual(found.count, 3)
            let frame = try XCTUnwrap(frameWrapper(of: found[0], in: content))
            var before = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(found[2], frame, &before), 0)
            XCTAssertGreaterThan(before.origin.y + before.size.height, 160, "the third button is clipped")
            _ = gtk_widget_grab_focus(found[0])
            _ = gtk_widget_child_focus(window, GTK_DIR_TAB_FORWARD)
            _ = gtk_widget_child_focus(window, GTK_DIR_TAB_FORWARD)
            // The viewport scrolls on a later frame.
            func inView() -> Bool {
                var b = graphene_rect_t()
                return gtk_widget_compute_bounds(found[2], frame, &b) != 0
                    && b.origin.y >= 0 && b.origin.y + b.size.height <= Float(gtk_widget_get_height(frame))
            }
            waitUntil(inView)
            // The window isn't active in a headless session, so has_focus is
            // false; the window's focus widget is what keyboard input reaches.
            XCTAssertEqual(gtk_window_get_focus(windowPointer(window)), found[2],
                           "startsClipped: \(startsClipped)")
            var bounds = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(found[2], frame, &bounds), 0)
            XCTAssertGreaterThanOrEqual(bounds.origin.y, 0, "startsClipped: \(startsClipped)")
            XCTAssertLessThanOrEqual(bounds.origin.y + bounds.size.height,
                                     Float(gtk_widget_get_height(frame)), "startsClipped: \(startsClipped)")
        }
    }

    /// A control that has focus when its frame starts clipping is scrolled
    /// into view once the new slot is laid out.
    func testFocusedControlStaysVisibleWhenFrameStartsClipping() throws {
        Probe.binding = nil
        let view = Stateful(initial: 0) { n in
            VStack(spacing: 8) {
                Text(n == 0 ? "" : "a\nb\nc\nd\ne\nf\ng\nh")
                Button("First") {}
                Button("Second") {}
                Button("Third") {}
            }
            .frame(width: 120, height: 160, alignment: .topLeading)
        }
        let content = widgetFromOpaque(gtkRenderView(view))
        let window = try presentedWindow(content)
        defer { gtk_window_destroy(windowPointer(window)); spin() }
        var found: [Widget] = []
        walk(content) {
            if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkButton" { found.append($0) }
        }
        XCTAssertEqual(found.count, 3)
        _ = gtk_widget_grab_focus(found[2])
        Probe.binding?.wrappedValue = 1
        func visible() -> Bool {
            guard let frame = frameWrapper(of: found[2], in: content) else { return false }
            var b = graphene_rect_t()
            return gtk_widget_compute_bounds(found[2], frame, &b) != 0
                && b.origin.y >= 0 && b.origin.y + b.size.height <= Float(gtk_widget_get_height(frame))
        }
        waitUntil { descendant(of: content, typeName: "GtkViewport") != nil && visible() }
        XCTAssertNotNil(descendant(of: content, typeName: "GtkViewport"), "the frame clips")
        XCTAssertEqual(gtk_window_get_focus(windowPointer(window)), found[2])
        XCTAssertTrue(visible(), "the focused button is scrolled into view")
    }

    /// A frame that keeps clipping while its clip size changes keeps its
    /// scroll position on the axis that didn't change.
    func testClippedFrameKeepsScrollPositionAcrossResize() throws {
        Probe.binding = nil
        let view = Stateful(initial: 0) { n in
            VStack(alignment: .leading, spacing: 0) {
                Text(word(n))
                ForEach(0..<20, id: \.self) { Text("row \($0)") }
            }
            .frame(width: 200, height: 60, alignment: .topLeading)
        }
        let content = widgetFromOpaque(gtkRenderView(view))
        let window = try presentedWindow(content)
        defer { gtk_window_destroy(windowPointer(window)); spin() }
        let scrolled = try XCTUnwrap(descendant(of: content, typeName: "GtkScrolledWindow"))
        let adjustment = try XCTUnwrap(gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled)))
        gtk_adjustment_set_value(adjustment, 80)
        XCTAssertEqual(gtk_adjustment_get_value(adjustment), 80)
        Probe.binding?.wrappedValue = 1
        waitUntil { label(in: content, text: word(1)).map { gtk_widget_get_width($0) > 100 } ?? false }
        let after = try XCTUnwrap(descendant(of: content, typeName: "GtkScrolledWindow"))
        let afterAdjustment = try XCTUnwrap(gtk_scrolled_window_get_vadjustment(OpaquePointer(after)))
        XCTAssertEqual(gtk_adjustment_get_value(afterAdjustment), 80)
        XCTAssertEqual(after, scrolled, "the clipping slot is kept")
        var bounds = graphene_rect_t()
        let wide = try XCTUnwrap(label(in: content, text: word(1)))
        XCTAssertNotEqual(gtk_widget_compute_bounds(wide, content, &bounds), 0)
        // The new width is the label's natural width, measured with whatever
        // font this machine resolves (165 on one desktop, 156 on CI), not a
        // fixed number (#99).
        var natural: gint = 0
        gtk_widget_measure(wide, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
        XCTAssertGreaterThan(natural, 100, "the wide word is wider than the narrow one")
        XCTAssertEqual(bounds.size.width, Float(natural), accuracy: 1, "the content has its new width")
    }

    /// A context menu's popover is attached to the widget it is on, here the
    /// layout container. It isn't laid out, as with GtkFixed.
    func testContextMenuPopoverIsNotLaidOut() throws {
        func width<V: View>(_ view: V) throws -> gint {
            let root = try render(view)
            defer { g_object_unref(gpointer(root)) }
            var natural: gint = 0
            gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
            return natural
        }
        XCTAssertEqual(
            try width(HStack(spacing: 8) { Text("A"); Text("B") }.contextMenu { MenuItem("Copy") {} }),
            try width(HStack(spacing: 8) { Text("A"); Text("B") }))
    }

    /// A frame with a context menu starts and stops clipping.
    func testFrameWithContextMenuFollowsTextCrossingItsSize() throws {
        for (from, to) in [(0, 1), (1, 0)] {
            try check(from: from, to: to) { n in
                VStack {
                    Text(word(n)).frame(width: 100, height: 40, alignment: .trailing)
                        .contextMenu { MenuItem("Copy") {} }
                }
            }
            // The text has its own state inside the frame, so the frame and
            // its popover stay while the text changes.
            Probe.binding = nil
            func make(_ initial: Int) -> some View {
                Stateful(initial: initial) { n in Text(word(n)) }
                    .frame(width: 100, height: 40, alignment: .trailing)
                    .contextMenu { MenuItem("Copy") {} }
            }
            let root = try render(make(from))
            defer { g_object_unref(gpointer(root)) }
            Probe.binding?.wrappedValue = to
            spin()
            _ = positions(in: root)
            spin()
            let fresh = try render(make(to))
            defer { g_object_unref(gpointer(fresh)) }
            XCTAssertEqual(positions(in: root), positions(in: fresh), "\(from) → \(to)")
        }
    }

    /// Children are placed at the shared layout's origins, half points
    /// included, as GtkFixed placed them.
    func testCenteredChildKeepsFractionalOrigin() throws {
        for small in ["i", "ii", "iii", "iiii"] {
            let root = try render(ZStack { Text("WWW"); Text(small) })
            defer { g_object_unref(gpointer(root)) }
            var natural: gint = 0, height: gint = 0
            gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
            gtk_widget_measure(root, GTK_ORIENTATION_VERTICAL, -1, nil, &height, nil, nil)
            gtk_widget_allocate(root, natural, height, -1, nil)
            let big = try XCTUnwrap(gtk_widget_get_first_child(root))
            let child = try XCTUnwrap(gtk_widget_get_next_sibling(big))
            var bounds = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(child, root, &bounds), 0)
            let expected = (Float(gtk_widget_get_width(big)) - Float(gtk_widget_get_width(child))) / 2
            XCTAssertEqual(bounds.origin.x, expected, small)
        }
    }

    /// A child view with its own state rebuilds itself; its parent's HStack
    /// must still move the neighbour.
    func testHStackFollowsChildHostRebuild() throws {
        Probe.binding = nil
        let root = try render(HStack { SelfRebuilding(); Text("END") })
        defer { g_object_unref(gpointer(root)) }
        let before = try XCTUnwrap(positions(in: root)["END"])
        Probe.binding?.wrappedValue = 1
        spin()
        let after = try XCTUnwrap(positions(in: root)["END"])
        let fresh = try render(HStack { Text(word(1)).bold(); Text("END") })
        defer { g_object_unref(gpointer(fresh)) }
        XCTAssertGreaterThan(after.x, before.x + 50)
        XCTAssertEqual(after, positions(in: fresh)["END"])
    }

    /// Renders `make(from)`, changes the state to `to` in place, and compares
    /// every label's frame with a fresh render of `make(to)`.
    private func check<V: View>(from: Int = 0, to: Int = 1,
                                line: UInt = #line,
                                _ make: @escaping (Int) -> V) throws {
        Probe.binding = nil
        let root = try render(Stateful(initial: from, make: make))
        defer { g_object_unref(gpointer(root)) }
        let before = positions(in: root)
        Probe.binding?.wrappedValue = to
        spin()
        // A frame that starts or stops clipping changes its slot at idle
        // after a layout pass, as the frame clock would run one.
        _ = positions(in: root)
        spin()
        let after = positions(in: root)
        let fresh = try render(Stateful(initial: to, make: make))
        defer { g_object_unref(gpointer(fresh)) }
        XCTAssertNotEqual(before, after, "the change didn't move anything", line: line)
        XCTAssertEqual(after, positions(in: fresh), line: line)
    }
}

// MARK: - Fixtures

private enum Probe {
    nonisolated(unsafe) static var binding: Binding<Int>?
}

private func word(_ n: Int) -> String { n == 0 ? "i" : "WWWWWWWWWWWW" }

private struct Stateful<V: View>: View {
    @SwiftOpenUI.State var n: Int
    let make: (Int) -> V
    init(initial: Int, make: @escaping (Int) -> V) {
        _n = SwiftOpenUI.State(wrappedValue: initial)
        self.make = make
    }
    var body: some View {
        if Probe.binding == nil { Probe.binding = $n }
        return make(n)
    }
}

/// `.bold()` has no descriptor, so this view rebuilds fully on every change.
private struct SelfRebuilding: View {
    @SwiftOpenUI.State var n = 0
    var body: some View {
        if Probe.binding == nil { Probe.binding = $n }
        return Text(word(n)).bold()
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct Frame: Equatable, CustomStringConvertible {
    let x, y, width, height: Int
    /// The size of the nearest ancestor that clips it, if any.
    let clip: [Int]?
    var description: String {
        "(\(x), \(y), \(width)×\(height)\(clip.map { ", clipped to \($0[0])×\($0[1])" } ?? ""))"
    }
}

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

/// Runs the main loop until `condition` holds, for at most two seconds: the
/// frame clock of a presented window runs on its own schedule.
private func waitUntil(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(2)
    while !condition(), Date() < deadline {
        spin()
        usleep(5_000)
    }
    spin()
}

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func clipSize(of widget: Widget, below root: Widget) -> [Int]? {
    var ancestor = gtk_widget_get_parent(widget)
    while let current = ancestor, current != root {
        if gtk_widget_get_overflow(current) == GTK_OVERFLOW_HIDDEN {
            return [Int(gtk_widget_get_width(current)), Int(gtk_widget_get_height(current))]
        }
        ancestor = gtk_widget_get_parent(current)
    }
    return nil
}

private func windowPointer(_ widget: Widget) -> UnsafeMutablePointer<GtkWindow> {
    UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkWindow.self)
}

private func presentedWindow(_ content: Widget) throws -> Widget {
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 300, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        gtk_window_destroy(windowPointer(window))
        throw XCTSkip("window never allocated (no compositor?)")
    }
    return window
}

private func descendant(of root: Widget, typeName: String) -> Widget? {
    var found: Widget?
    walk(root) {
        if found == nil, String(cString: g_type_name(gtk_swift_get_widget_type($0))) == typeName { found = $0 }
    }
    return found
}

private func label(in root: Widget, text: String) -> Widget? {
    var found: Widget?
    walk(root) {
        if found == nil, gtk_swift_is_label($0) != 0,
           let t = gtk_label_get_text(OpaquePointer($0)), String(cString: t) == text { found = $0 }
    }
    return found
}

private func firstButton(in root: Widget) -> Widget? {
    var found: Widget?
    walk(root) {
        if found == nil, String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkButton" { found = $0 }
    }
    return found
}

/// The nearest ancestor up to `root` that hides its overflow: the frame.
private func frameWrapper(of widget: Widget, in root: Widget) -> Widget? {
    var ancestor = gtk_widget_get_parent(widget)
    while let current = ancestor {
        if current == root { return nil }
        if gtk_widget_get_overflow(current) == GTK_OVERFLOW_HIDDEN { return current }
        ancestor = gtk_widget_get_parent(current)
    }
    return nil
}

/// Allocates `root` at its natural size and returns each label's frame in it,
/// keyed by its text.
private func positions(in root: Widget) -> [String: Frame] {
    var minW: gint = 0, natW: gint = 0, minH: gint = 0, natH: gint = 0
    gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, &minW, &natW, nil, nil)
    gtk_widget_measure(root, GTK_ORIENTATION_VERTICAL, natW, &minH, &natH, nil, nil)
    gtk_widget_allocate(root, natW, natH, -1, nil)
    var result: [String: Frame] = [:]
    walk(root) { widget in
        guard gtk_swift_is_label(widget) != 0,
              let text = gtk_label_get_text(OpaquePointer(widget)) else { return }
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_bounds(widget, root, &bounds) != 0 else { return }
        result[String(cString: text)] = Frame(
            x: Int(bounds.origin.x.rounded()), y: Int(bounds.origin.y.rounded()),
            width: Int(bounds.size.width.rounded()), height: Int(bounds.size.height.rounded()),
            clip: clipSize(of: widget, below: root))
    }
    return result
}
#endif
