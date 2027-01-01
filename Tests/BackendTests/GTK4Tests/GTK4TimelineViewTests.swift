import XCTest
import Foundation
import Observation
import CGTK
import CGTKBridge
import SwiftOpenUI
@testable import BackendGTK4

/// TimelineView on GTK4 (docs/proposals/timeline-view.md, tests 4 to 12): at
/// each entry only its own content updates, and only while it's on screen.
///
/// The time is set by the tests. The frames and timers are real, and look at
/// that time.
final class GTK4TimelineViewTests: XCTestCase {
    private var realNow: (() -> Date)!
    private var realFrameTime: ((OpaquePointer) -> Date)!
    private var realIsSuspended: ((UnsafeMutablePointer<GtkWindow>) -> Bool)!

    override func setUpWithError() throws {
        guard gtk_init_check() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
        realNow = GTKTimelineClock.now
        realFrameTime = GTKTimelineClock.frameTime
        realIsSuspended = GTKSuspendedWindow.isSuspended
        now = start
        isSuspended = false
        GTKSuspendedWindow.isSuspended = { _ in isSuspended }
        GTKTimelineClock.now = { now }
        GTKTimelineClock.frameTime = { _ in now }
        probe = Probe()
    }

    override func tearDown() {
        if let realNow { GTKTimelineClock.now = realNow }
        if let realFrameTime { GTKTimelineClock.frameTime = realFrameTime }
        if let realIsSuspended { GTKSuspendedWindow.isSuspended = realIsSuspended }
        super.tearDown()
    }

    // MARK: - Updates

    func testContentShowsEachFrame() {
        let window = show(TimelineView(.animation) { Text(time($0)) })
        defer { close(window) }
        for ms in [0, 16, 33, 50] {
            advance(to: ms)
            XCTAssertEqual(labels(in: window), ["\(ms) ms"])
        }
    }

    func testMinimumIntervalSkipsFrames() {
        let window = show(TimelineView(.animation(minimumInterval: 0.1)) { Text(time($0)) })
        defer { close(window) }
        for (ms, shown) in [(50, 0), (101, 101), (150, 101), (202, 202)] {
            advance(to: ms)
            XCTAssertEqual(labels(in: window), ["\(shown) ms"], "at \(ms) ms")
        }
    }

    func testContentShowsEachPeriodicEntry() {
        let window = show(TimelineView(.periodic(from: start, by: 0.02)) { Text(time($0)) })
        defer { close(window) }
        // The exact entry, not the time it is shown at. Missed ones are skipped.
        for (ms, shown) in [(0, 0), (19, 0), (21, 20), (45, 40), (3_600_005, 3_600_000)] {
            advance(to: ms)
            XCTAssertEqual(labels(in: window), ["\(shown) ms"], "at \(ms) ms")
        }
    }

    /// Set back an hour, the clock of a schedule goes back with it.
    func testClockIsSetBack() {
        let window = show(VStack {
            TimelineView(.periodic(from: start, by: 0.02)) { Text(time($0)) }
            TimelineView(.animation(minimumInterval: 0.02)) { Text(time($0)) }
        })
        defer { close(window) }
        advance(to: 3_600_000)
        XCTAssertEqual(labels(in: window), ["3600000 ms", "3600000 ms"])
        advance(to: 40)
        XCTAssertEqual(labels(in: window), ["40 ms", "40 ms"])
    }

    /// The last date of an explicit schedule only ends it.
    func testExplicitScheduleEnds() {
        let dates = [10, 20, 30].map { start.addingTimeInterval(Double($0) / 1000) }
        let window = show(TimelineView(.explicit(dates)) { context -> Text in
            probe.contents += 1
            return Text(time(context))
        })
        defer { close(window) }
        XCTAssertEqual(labels(in: window), ["10 ms"])
        advance(to: 21)
        XCTAssertEqual(labels(in: window), ["20 ms"])
        let contents = probe.contents
        advance(to: 100)
        XCTAssertEqual(labels(in: window), ["20 ms"])
        XCTAssertEqual(probe.contents, contents, "evaluated after the schedule's end")
    }

    /// With the real clock and real timers.
    func testRealTime() {
        GTKTimelineClock.now = realNow
        GTKTimelineClock.frameTime = realFrameTime
        var periodic: [Date] = [], animation: [Date] = []
        let window = show(VStack {
            TimelineView(.periodic(from: .now, by: 0.05)) { context -> Text in
                if periodic.last != context.date { periodic.append(context.date) }
                return Text("a")
            }
            TimelineView(.animation) { context -> Text in
                if animation.last != context.date { animation.append(context.date) }
                return Text("b")
            }
        })
        defer { close(window) }
        settleWindows(atLeast: 0.5)
        XCTAssertGreaterThan(periodic.count, 4)
        XCTAssertLessThanOrEqual(periodic.count, 20)
        XCTAssertGreaterThan(animation.count, 5)
        XCTAssertEqual(animation, animation.sorted())
        XCTAssertEqual(animation.last!.timeIntervalSinceNow, 0, accuracy: 0.5)
    }

    func testPausedShowsOneFrameUntilResumed() {
        let window = show(Parent { n in TimelineView(.animation(paused: n != 1)) { Text(time($0)) } })
        defer { close(window) }
        advance(to: 50)
        XCTAssertEqual(labels(in: window), ["0 ms"])
        set(1)
        XCTAssertEqual(labels(in: window), ["50 ms"])
        advance(to: 70)
        XCTAssertEqual(labels(in: window), ["70 ms"])
        set(2)
        advance(to: 90)
        XCTAssertEqual(labels(in: window), ["70 ms"])
    }

    // MARK: - Only the timeline updates

    /// A sibling's and the parent's body don't run, and their widgets stay.
    func testOnlyTheTimelineUpdates() throws {
        let window = show(Parent { _ in
            let _ = probe.parents += 1
            VStack { Sibling(); TimelineView(.animation) { Text(time($0)) } }
        })
        defer { close(window) }
        let sibling = try XCTUnwrap(label("sibling", in: window))
        let counts = (probe.parents, probe.siblings)
        for ms in [16, 33, 50] { advance(to: ms) }
        XCTAssertEqual(labels(in: window), ["sibling", "50 ms"])
        XCTAssertEqual(probe.parents, counts.0)
        XCTAssertEqual(probe.siblings, counts.1)
        XCTAssertEqual(label("sibling", in: window), sibling)
    }

    /// Content that reads a model rebuilds for it, not its parent.
    func testModelReadInTheContent() {
        let model = Model()
        let window = show(Parent { _ in
            let _ = probe.parents += 1
            TimelineView(.animation) { Text("\(time($0)) \(model.value)") }
        })
        defer { close(window) }
        let parents = probe.parents
        for ms in [16, 33, 50] {
            model.value += 1
            advance(to: ms)
            XCTAssertEqual(labels(in: window), ["\(ms) ms \(model.value)"])
        }
        model.value = 9
        settle()
        XCTAssertEqual(labels(in: window), ["50 ms 9"], "between two entries")
        XCTAssertEqual(probe.parents, parents)
    }

    /// The same label and drawing area all along, drawing the new content.
    func testTextAndCanvasUpdateInPlace() throws {
        var drawn: [String] = []
        let window = show(TimelineView(.animation) { context in
            VStack {
                Text(time(context))
                Canvas { _, _ in drawn.append(time(context)) }.frame(width: 50, height: 50)
            }
        })
        defer { close(window) }
        let label = try XCTUnwrap(find(in: window) { text(of: $0) != nil })
        let area = try XCTUnwrap(find(in: window) { typeName($0) == "GtkDrawingArea" })
        for ms in [16, 33, 50] {
            drawn = []
            advance(to: ms)
            XCTAssertEqual(text(of: label), "\(ms) ms")
            XCTAssertEqual(drawn.last, "\(ms) ms")
        }
        XCTAssertEqual(find(in: window) { typeName($0) == "GtkDrawingArea" }, area)
    }

    // MARK: - What the content keeps

    /// Each entry needs new widgets here: a row is added.
    func testStateAndAppearanceSurvive() {
        let window = show(Parent { n in
            TimelineView(.animation) { context in
                VStack { Counter(); ForEach(0..<milliseconds(context)) { Text("row \($0)") }; Text("n \(n)") }
            }
        })
        defer { close(window) }
        probe.counter?.wrappedValue = 5
        settle()
        for ms in 1...3 { advance(to: ms) }
        XCTAssertEqual(labels(in: window), ["count 5", "row 0", "row 1", "row 2", "n 0"])
        set(1)
        XCTAssertEqual(labels(in: window), ["count 5", "row 0", "row 1", "row 2", "n 1"])
        advance(to: 4)
        XCTAssertEqual(labels(in: window), ["count 5", "row 0", "row 1", "row 2", "row 3", "n 1"])
        XCTAssertEqual(probe.events, ["appear"])
    }

    func testFocusAndCaretSurvive() throws {
        let window = show(TimelineView(.animation) { context in
            VStack {
                ForEach(0..<milliseconds(context)) { Text("row \($0)") }
                TextField("field", text: .constant("some text"))
            }
        })
        defer { close(window) }
        func field() -> Widget? { find(in: window) { typeName($0) == "GtkText" } }
        let first = try XCTUnwrap(field())
        gtk_widget_grab_focus(first)
        gtk_editable_set_position(OpaquePointer(first), 4)
        for ms in 1...3 {
            advance(to: ms)
            let field = try XCTUnwrap(field())
            XCTAssertEqual(gtk_widget_is_focus(field), 1, "after \(ms) ms")
            XCTAssertEqual(gtk_editable_get_position(OpaquePointer(field)), 4, "after \(ms) ms")
        }
        XCTAssertEqual(labels(in: window).filter { $0.hasPrefix("row") }.count, 3)
    }

    // MARK: - The parent rebuilds

    /// The new content shows at once, for the same entry.
    func testParentReplacesTheContent() {
        let window = show(Parent { n in TimelineView(.animation(minimumInterval: 0.1)) { Text("\(time($0)) n \(n)") } })
        defer { close(window) }
        advance(to: 120)
        advance(to: 150)
        set(1)
        XCTAssertEqual(labels(in: window), ["120 ms n 1"])
        // And the next one comes when it was due.
        advance(to: 210)
        XCTAssertEqual(labels(in: window), ["120 ms n 1"])
        advance(to: 220)
        XCTAssertEqual(labels(in: window), ["220 ms n 1"])
    }

    func testParentReplacesTheSchedule() {
        let window = show(Parent { n in
            TimelineView(.periodic(from: start, by: n == 0 ? 0.02 : 0.05)) { Text(time($0)) }
        })
        defer { close(window) }
        advance(to: 70)
        XCTAssertEqual(labels(in: window), ["60 ms"])
        set(1)
        XCTAssertEqual(labels(in: window), ["50 ms"])
        advance(to: 101)
        XCTAssertEqual(labels(in: window), ["100 ms"])
    }

    /// A change next to the timeline updates the parent in place, as without
    /// one: its other widgets stay, and the timeline takes the new content.
    func testParentUpdatesInPlace() throws {
        let window = show(Parent { n in
            VStack { Text("n \(n)"); TimelineView(.animation) { Text("\(time($0)) of \(n)") }; Text("below \(n)") }
        })
        defer { close(window) }
        let held = ["n 0", "0 ms of 0", "below 0"].compactMap { label($0, in: window) }
        XCTAssertEqual(held.count, 3)
        held.forEach { g_object_ref(gpointer($0)) }
        defer { held.forEach { g_object_unref(gpointer($0)) } }
        for n in 1...3 {
            set(n)
            XCTAssertEqual(held.map(text), ["n \(n)", "\(16 * n - 16) ms of \(n)", "below \(n)"])
            advance(to: 16 * n)
            XCTAssertEqual(labels(in: window), ["n \(n)", "\(16 * n) ms of \(n)", "below \(n)"])
        }
    }

    /// The same with content that gets new widgets at each entry.
    func testParentUpdatesInPlaceAroundNewWidgets() throws {
        let window = show(Parent { n in
            VStack {
                Text("n \(n)")
                TimelineView(.animation) { context in
                    VStack { ForEach(0..<milliseconds(context)) { Text("row \($0) of \(n)") } }
                }
                Text("below \(n)")
            }
        })
        defer { close(window) }
        let below = try XCTUnwrap(label("below 0", in: window))
        g_object_ref(gpointer(below))
        defer { g_object_unref(gpointer(below)) }
        for n in 1...3 {
            advance(to: n)
            set(n)
            XCTAssertEqual(labels(in: window), ["n \(n)"] + (0..<n).map { "row \($0) of \(n)" } + ["below \(n)"])
            XCTAssertEqual(text(of: below), "below \(n)")
        }
    }

    /// A drag next to the timeline that changes a model goes on, also with
    /// the timeline in a view with state of its own.
    func testDragNextToTheTimelineGoesOn() throws {
        for isInChild in [false, true] {
            let model = Model()
            let window = show(Parent { _ in
                VStack {
                    Text("value \(model.value)")
                    if isInChild {
                        WithState(value: model.value)
                    } else {
                        TimelineView(.animation) { Text("\(time($0)) of \(model.value)") }
                    }
                }
            })
            defer { close(window) }
            now = start
            probe.counter?.wrappedValue = 7
            settle()
            let dragged = try XCTUnwrap(label("value 0", in: window))
            g_object_ref(gpointer(dragged))
            defer { g_object_unref(gpointer(dragged)) }
            let drag = NSObject()
            GTKViewHost.beginDrag(ObjectIdentifier(drag), widget: dragged)
            for n in 1...3 {
                model.value = n
                advance(to: n * 16)
                XCTAssertNotNil(gtk_widget_get_root(dragged), "in child: \(isInChild): the dragged widget went")
                XCTAssertEqual(text(of: dragged), "value \(n)", "in child: \(isInChild)")
            }
            GTKViewHost.endDrag(ObjectIdentifier(drag))
            settle()
            XCTAssertEqual(labels(in: window), ["value 3", "48 ms of 3" + (isInChild ? " own 7" : "")])
        }
    }

    /// The timeline of a child with state shows that state, and what its
    /// parent passes in, not a new copy's.
    func testTimelineInAChildWithState() {
        let window = show(Parent { n in VStack { Text("n \(n)"); WithState(value: n) } })
        defer { close(window) }
        probe.counter?.wrappedValue = 7
        settle()
        for n in 1...3 {
            set(n)
            advance(to: n * 16)
            XCTAssertEqual(labels(in: window), ["n \(n)", "\(n * 16) ms of \(n) own 7"])
        }
    }

    /// A schedule that counts from when it starts isn't started again.
    func testCustomScheduleGoesOnAfterParentRebuild() {
        let window = show(Parent { n in TimelineView(Countdown()) { Text("\(time($0)) n \(n)") } })
        defer { close(window) }
        advance(to: 45)
        XCTAssertEqual(labels(in: window), ["40 ms n 0"])
        set(1)
        XCTAssertEqual(labels(in: window), ["40 ms n 1"])
        advance(to: 1000)
        XCTAssertEqual(labels(in: window), ["60 ms n 1"])
    }

    /// The same schedule goes on where it is, also in a full rebuild of the
    /// parent. Another one starts.
    func testSameScheduleIsNotReadAgain() {
        for rebuildsInFull in [false, true] {
            let window = show(Parent { n in
                VStack {
                    TimelineView(Countdown(step: n < 2 ? 0.02 : 0.03)) { Text("\(time($0)) n \(n)") }
                    if rebuildsInFull, n == 1 { Text("new") }
                }
            })
            defer { close(window) }
            advance(to: 45)
            XCTAssertEqual(probe.reads, 1)
            set(1)
            XCTAssertEqual(labels(in: window).first, "40 ms n 1")
            XCTAssertEqual(probe.reads, 1, "in full: \(rebuildsInFull)")
            set(2)
            XCTAssertEqual(labels(in: window).first, "30 ms n 2")
            XCTAssertEqual(probe.reads, 2, "in full: \(rebuildsInFull)")
            now = start
        }
    }

    /// It never has another entry, so it keeps the date it was first shown with.
    func testEmptyScheduleKeepsItsDate() throws {
        let window = show(Parent { n in TimelineView(.explicit([Date]())) { Text("\(time($0)) n \(n)") } })
        defer { close(window) }
        advance(to: 50)
        set(1)
        XCTAssertEqual(labels(in: window), ["0 ms n 1"])
        let content = try XCTUnwrap(gtk_window_get_child(windowPointer(window)))
        gtk_widget_set_visible(content, 0)
        advance(to: 100)
        gtk_widget_set_visible(content, 1)
        settle()
        XCTAssertEqual(labels(in: window), ["0 ms n 1"])
    }

    func testSchedulesAreComparedByValue() {
        final class Shared {}
        struct WithObject { let object: Shared }
        struct WithClosure { let dates: () -> [Date] }
        let shared = Shared()
        XCTAssertTrue(gtkIsSameSchedule(ExplicitTimelineSchedule([start]), ExplicitTimelineSchedule([start])))
        XCTAssertFalse(gtkIsSameSchedule(ExplicitTimelineSchedule([start]), ExplicitTimelineSchedule([now, now])))
        XCTAssertTrue(gtkIsSameSchedule(WithObject(object: shared), WithObject(object: shared)))
        XCTAssertFalse(gtkIsSameSchedule(WithObject(object: shared), WithObject(object: Shared())))
        XCTAssertFalse(gtkIsSameSchedule(WithClosure { [] }, WithClosure { [] }))
    }

    // MARK: - Where it is

    /// A button with a timeline in its label acts on its new values.
    func testInAButtonsLabel() throws {
        let window = show(Parent { n in
            Button(action: { probe.events.append("pressed \(n)") }) {
                TimelineView(.animation) { Text("\(time($0)) of \(n)") }
            }
        })
        defer { close(window) }
        for n in 1...2 {
            set(n)
            advance(to: n * 16)
            XCTAssertEqual(labels(in: window), ["\(n * 16) ms of \(n)"])
            click(try XCTUnwrap(find(in: window) { typeName($0) == "GtkButton" }))
        }
        XCTAssertEqual(probe.events, ["pressed 1", "pressed 2"])
    }

    func testInLazyRows() {
        let window = show(Parent { n in
            List { ForEach(0..<3) { row in TimelineView(.animation) { Text("\(row): \(time($0)) of \(n)") } } }
        })
        defer { close(window) }
        for n in 1...2 {
            advance(to: n * 16)
            set(n)
            XCTAssertEqual(labels(in: window), (0..<3).map { "\($0): \(n * 16) ms of \(n)" })
        }
    }

    /// The inner one follows its own schedule, with the outer one's values.
    func testInAnotherTimeline() {
        let window = show(TimelineView(.periodic(from: start, by: 0.1)) { outer in
            TimelineView(.periodic(from: start, by: 0.02)) { Text("\(time($0)) in \(time(outer))") }
        })
        defer { close(window) }
        for (ms, shown) in [(45, "40 ms in 0 ms"), (105, "100 ms in 100 ms"), (125, "120 ms in 100 ms")] {
            advance(to: ms)
            XCTAssertEqual(labels(in: window), [shown])
        }
    }

    func testSeveralViewsInTheContent() {
        let window = show(HStack { TimelineView(.animation) { Text(time($0)); Text("b") }; Text("c") })
        defer { close(window) }
        advance(to: 16)
        XCTAssertEqual(labels(in: window), ["16 ms", "b", "c"])
    }

    // MARK: - Hidden

    /// Nothing is evaluated while hidden. Shown again, it's the entry for now.
    func testHiddenStopsUpdates() throws {
        for animates in [true, false] {
            now = start
            let window = animates
                ? show(TimelineView(.animation) { counted($0) })
                : show(TimelineView(.periodic(from: start, by: 0.02)) { counted($0) })
            defer { close(window) }
            let content = try XCTUnwrap(gtk_window_get_child(windowPointer(window)))
            gtk_widget_set_visible(content, 0)
            settle()
            let contents = probe.contents
            advance(to: 100)
            XCTAssertEqual(probe.contents, contents, "animates: \(animates)")
            gtk_widget_set_visible(content, 1)
            settle()
            XCTAssertEqual(labels(in: window), ["100 ms"], "animates: \(animates)")
            advance(to: 120)
            XCTAssertEqual(labels(in: window), ["120 ms"], "animates: \(animates)")
        }
    }

    /// Shown again, it doesn't wait for the rest of a long interval. A rebuild
    /// of its parent does.
    func testLongIntervalUpdatesWhenShownAgain() throws {
        let window = show(Parent { n in
            VStack {
                TimelineView(.animation(minimumInterval: 60)) { Text(time($0)) }
                if n == 1 { Text("new") }
            }
        })
        defer { close(window) }
        advance(to: 50)
        set(1)
        XCTAssertEqual(labels(in: window), ["0 ms", "new"])
        let content = try XCTUnwrap(gtk_window_get_child(windowPointer(window)))
        gtk_widget_set_visible(content, 0)
        set(2) // a rebuild while hidden doesn't count as being shown
        advance(to: 100)
        gtk_widget_set_visible(content, 1)
        settle()
        XCTAssertEqual(labels(in: window), ["100 ms"])
        set(1)
        advance(to: 150)
        XCTAssertEqual(labels(in: window), ["100 ms", "new"])
    }

    /// Its own content hides it, in the middle of an update.
    func testContentThatHidesTheViewStopsUpdates() throws {
        for animates in [true, false] {
            now = start
            var hidden: Widget?
            func content(_ context: TimelineViewDefaultContext) -> Text {
                if milliseconds(context) >= 20, let hidden { gtk_widget_set_visible(hidden, 0) }
                return counted(context)
            }
            let window = animates
                ? show(TimelineView(.animation) { content($0) })
                : show(TimelineView(.periodic(from: start, by: 0.02)) { content($0) })
            defer { close(window) }
            hidden = try XCTUnwrap(gtk_window_get_child(windowPointer(window)))
            advance(to: 20)
            let contents = probe.contents
            XCTAssertEqual(labels(in: window), ["20 ms"], "animates: \(animates)")
            for ms in [40, 60] { advance(to: ms) }
            XCTAssertEqual(probe.contents, contents, "animates: \(animates)")
        }
    }

    /// A tab that isn't selected.
    func testHiddenTabStopsUpdates() throws {
        let window = show(TabView {
            Tab("a") { TimelineView(.animation) { counted($0) } }
            Tab("b") { Text("other") }
        })
        defer { close(window) }
        let stack = try XCTUnwrap(find(in: window) { typeName($0) == "GtkStack" })
        func select(_ id: String) {
            gtk_stack_set_visible_child_name(OpaquePointer(stack), id)
            settleWindows(atLeast: 0.4) // with its transition
        }
        advance(to: 16)
        let shown = probe.contents
        advance(to: 33)
        XCTAssertGreaterThan(probe.contents, shown)
        select("b")
        let contents = probe.contents
        for ms in [50, 66, 83] { advance(to: ms) }
        XCTAssertEqual(probe.contents, contents)
        select("a")
        XCTAssertTrue(labels(in: stack).contains("83 ms"), "\(labels(in: stack))")
    }

    // MARK: - Suspended window (#717)

    /// A minimized window stays mapped, but GTK says that it is suspended.
    func testSuspendedStopsUpdates() {
        for animates in [true, false] {
            now = start
            let window = animates
                ? show(TimelineView(.animation) { counted($0) })
                : show(TimelineView(.periodic(from: start, by: 0.02)) { counted($0) })
            defer { close(window) }
            suspend(window)
            let contents = probe.contents
            for ms in [50, 100] { advance(to: ms) }
            XCTAssertEqual(probe.contents, contents, "animates: \(animates)")
            XCTAssertEqual(labels(in: window), ["0 ms"], "animates: \(animates)")
            suspend(window, false)
            XCTAssertEqual(labels(in: window), ["100 ms"], "animates: \(animates)")
            advance(to: 120)
            XCTAssertEqual(labels(in: window), ["120 ms"], "animates: \(animates)")
        }
    }

    /// It doesn't wait for the rest of a long interval when it is back.
    func testLongIntervalUpdatesAfterSuspension() {
        let window = show(TimelineView(.animation(minimumInterval: 60)) { Text(time($0)) })
        defer { close(window) }
        suspend(window)
        advance(to: 100)
        suspend(window, false)
        XCTAssertEqual(labels(in: window), ["100 ms"])
        advance(to: 150)
        XCTAssertEqual(labels(in: window), ["100 ms"])
    }

    /// A parent's change shows, but starts nothing: in the same widgets, and
    /// with new ones.
    func testParentChangesWhileSuspended() {
        for animates in [true, false] {
            for addsView in [false, true] {
                let name = "animates: \(animates), adds a view: \(addsView)"
                now = start
                let window = show(Parent { n in
                    VStack {
                        if animates {
                            TimelineView(.animation) { _ in counted("value \(n)") }
                        } else {
                            TimelineView(.periodic(from: start, by: 0.02)) { _ in counted("value \(n)") }
                        }
                        if addsView, n == 1 { Text("new") }
                    }
                })
                defer { close(window) }
                suspend(window)
                advance(to: 50)
                set(1)
                XCTAssertEqual(labels(in: window), addsView ? ["value 1", "new"] : ["value 1"], name)
                let contents = probe.contents
                for ms in [100, 150] { advance(to: ms) }
                XCTAssertEqual(probe.contents, contents, name)
                suspend(window, false)
                XCTAssertGreaterThan(probe.contents, contents, name)
            }
        }
    }

    /// In a window that is suspended before the view comes.
    func testViewAppearsWhileSuspended() {
        for animates in [true, false] {
            now = start
            let window = show(Parent { n in
                VStack {
                    if n == 1, animates { TimelineView(.animation) { counted($0) } }
                    if n == 1, !animates { TimelineView(.periodic(from: start, by: 0.02)) { counted($0) } }
                }
            })
            defer { close(window) }
            suspend(window)
            set(1)
            let contents = probe.contents
            advance(to: 100)
            XCTAssertEqual(probe.contents, contents, "animates: \(animates)")
            suspend(window, false)
            XCTAssertEqual(labels(in: window), ["100 ms"], "animates: \(animates)")
        }
    }

    /// It has never been shown, so it doesn't wait for the rest of its interval.
    func testLongIntervalThatAppearsWhileSuspended() {
        let window = show(Parent { n in
            VStack { if n == 1 { TimelineView(.animation(minimumInterval: 60)) { Text(time($0)) } } }
        })
        defer { close(window) }
        suspend(window)
        set(1)
        advance(to: 100)
        XCTAssertEqual(labels(in: window), ["0 ms"])
        suspend(window, false)
        XCTAssertEqual(labels(in: window), ["100 ms"])
    }

    /// In the middle of an update.
    func testSuspendedByItsContentStopsUpdates() {
        for animates in [true, false] {
            (now, isSuspended) = (start, false)
            var suspended: Widget?
            func content(_ context: TimelineViewDefaultContext) -> Text {
                if milliseconds(context) >= 20, let window = suspended, !isSuspended {
                    isSuspended = true
                    g_object_notify(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GObject.self), "suspended")
                }
                return counted(context)
            }
            let window = animates
                ? show(TimelineView(.animation) { content($0) })
                : show(TimelineView(.periodic(from: start, by: 0.02)) { content($0) })
            defer { close(window) }
            suspended = window
            advance(to: 20)
            XCTAssertEqual(labels(in: window), ["20 ms"], "animates: \(animates)")
            let contents = probe.contents
            for ms in [40, 60] { advance(to: ms) }
            XCTAssertEqual(probe.contents, contents, "animates: \(animates)")
        }
    }

    /// The window is watched only while the view is on screen.
    func testWatchingEndsWithTheView() throws {
        let window = show(Parent { n in
            VStack { if n == 0 { TimelineView(.periodic(from: start, by: 0.02)) { Text(time($0)) } } }
        })
        defer { close(window) }
        func isWatched() -> Bool {
            g_signal_has_handler_pending(gpointer(window), g_signal_lookup("notify", gtk_window_get_type()),
                                         g_quark_from_string("suspended"), 1) != 0
        }
        XCTAssertTrue(isWatched())
        let content = try XCTUnwrap(gtk_window_get_child(windowPointer(window)))
        gtk_widget_set_visible(content, 0)
        settle()
        XCTAssertFalse(isWatched(), "hidden")
        gtk_widget_set_visible(content, 1)
        settle()
        XCTAssertTrue(isWatched(), "shown again")
        set(1)
        XCTAssertFalse(isWatched(), "gone")
    }

    /// Nothing of it is left once its window closes or its view goes.
    func testTimelineGoesWithItsView() throws {
        for closes in [true, false] {
            let window = show(Parent { n in
                VStack {
                    if n == 0 {
                        TimelineView(.animation) { Text(time($0)) }
                        TimelineView(.periodic(from: start, by: 0.02)) { Text(time($0)) }
                    }
                }
            })
            weak var first: GTKTimeline?
            weak var second: GTKTimeline?
            do {
                var found: [GTKTimeline] = []
                _ = find(in: window) { widget in
                    GTKViewHost.owner(ofContainer: widget)?.lifecycle.timeline.map { found.append($0) }
                    return false
                }
                XCTAssertEqual(found.count, 2)
                (first, second) = (found.first, found.last)
            }
            XCTAssertNotNil(first)
            if closes { close(window) } else { set(1) }
            settle()
            XCTAssertNil(first, "closes: \(closes)")
            XCTAssertNil(second, "closes: \(closes)")
            if !closes { close(window) }
        }
    }
}

// MARK: - Fixtures

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
nonisolated(unsafe) private var now = start
nonisolated(unsafe) private var isSuspended = false
nonisolated(unsafe) private var probe = Probe()

private final class Probe {
    var n: Binding<Int>?
    var counter: Binding<Int>?
    var parents = 0
    var siblings = 0
    var contents = 0
    var reads = 0
    var events: [String] = []
}

@Observable private final class Model { var value = 0 }

/// Its content depends on its state.
private struct Parent<Content: View>: View {
    @SwiftOpenUI.ViewBuilder let content: (Int) -> Content
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        if probe.n == nil { probe.n = $n }
        return content(n)
    }
}

private struct Sibling: View {
    var body: some View {
        probe.siblings += 1
        return Text("sibling")
    }
}

/// Its own state is the probe's `counter`.
private struct WithState: View {
    let value: Int
    @SwiftOpenUI.State private var own = 0
    var body: some View {
        // The view shown, not a copy that is only described.
        if GTKViewHost.getCurrentRebuilding()?.lifecycle.recorder.isInPass == true { probe.counter = $own }
        return TimelineView(.animation) { Text("\(time($0)) of \(value) own \(own)") }
    }
}

private struct Counter: View {
    @SwiftOpenUI.State private var count = 0
    var body: some View {
        Text("count \(count)").onAppear { probe.events.append("appear"); probe.counter = $count }
            .onDisappear { probe.events.append("disappear") }
    }
}

/// Entries 0, 20, 40, 60 and 80 ms after it starts.
private struct Countdown: TimelineSchedule {
    var step = 0.02

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
        probe.reads += 1
        return (0..<5).map { startDate.addingTimeInterval(Double($0) * step) }
    }
}

private func milliseconds(_ context: TimelineViewDefaultContext) -> Int {
    Int((context.date.timeIntervalSince(start) * 1000).rounded())
}

private func time(_ context: TimelineViewDefaultContext) -> String { "\(milliseconds(context)) ms" }

private func counted(_ context: TimelineViewDefaultContext) -> Text { counted(time(context)) }

private func counted(_ text: String) -> Text {
    probe.contents += 1
    return Text(text)
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func show<V: View>(_ view: V) -> Widget {
    probe = Probe()
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 300, 300)
    setContent(widgetFromOpaque(gtkRenderView(view)), of: window)
    gtk_window_present(windowPointer(window))
    settle()
    return window
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    settle()
}

/// Long enough for a timer that waits for the next entry, 20 ms in most tests.
private func settle() { settleWindows(atLeast: 0.06) }

private func advance(to ms: Int) {
    now = start.addingTimeInterval(Double(ms) / 1000)
    settle()
}

/// As GTK tells that `window` was minimized, or is shown again.
private func suspend(_ window: Widget, _ suspended: Bool = true) {
    isSuspended = suspended
    g_object_notify(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GObject.self), "suspended")
    settle()
}

private func set(_ n: Int) {
    guard let binding = probe.n else { return XCTFail("no parent") }
    binding.wrappedValue = n
    settle()
}

/// Emit the button's "clicked" signal now (activate waits for a timeout).
private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}

private func find(in widget: Widget, _ match: (Widget) -> Bool) -> Widget? {
    if match(widget) { return widget }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if let found = find(in: c, match) { return found }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}

private func typeName(_ widget: Widget) -> String {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
}

private func text(of widget: Widget) -> String? {
    guard gtk_swift_is_label(widget) != 0 else { return nil }
    return gtk_label_get_text(OpaquePointer(widget)).map { String(cString: $0) }
}

private func label(_ string: String, in root: Widget) -> Widget? {
    find(in: root) { text(of: $0) == string }
}

private func labels(in root: Widget) -> [String] {
    var result: [String] = []
    _ = find(in: root) { text(of: $0).map { result.append($0) }; return false }
    return result
}
