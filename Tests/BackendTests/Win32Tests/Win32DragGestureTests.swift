import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// `.gesture(DragGesture(...))` on Win32, with SwiftUI's rules
/// (docs/proposals/canvas-gradients-drag-gesture.md). Mouse messages go where
/// Windows sends them: to the window with the capture, else to the deepest
/// window under the pointer.
final class Win32DragGestureTests: XCTestCase {
    private var window: HWND!
    private var root: HWND!

    override func setUp() {
        super.setUp()
        let hi = GetModuleHandleW(nil)!
        window = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW),
                                 0, 0, 700, 500, nil, nil, hi, nil)
        SetWindowSubclass(window, rootProc, 98, 0)
    }

    override func tearDown() {
        if GetCapture() != nil { ReleaseCapture() }
        DestroyWindow(window)
        pump()
        super.tearDown()
    }

    private func show(_ view: some View) throws {
        let hi = GetModuleHandleW(nil)!
        root = try XCTUnwrap(winRenderView(TopLeading(content: view), in: RenderContext(parent: window, hInstance: hi)))
        SetWindowPos(root, nil, 0, 0, 600, 400, UINT(SWP_NOZORDER))
        ShowWindow(window, SW_SHOWNOACTIVATE)
        // On top, so the window under a point is ours, as for a real click.
        SetWindowPos(window, HWND(bitPattern: -1), 40, 40, 0, 0, UINT(SWP_NOSIZE | SWP_NOACTIVATE))
        pump()
    }

    // MARK: Pointer

    /// Press, move and release at `point`, in the root's client pixels.
    private func press(_ point: (Int32, Int32)) { send(UINT(WM_LBUTTONDOWN), point, buttons: MK_LBUTTON) }
    private func move(_ point: (Int32, Int32)) { send(UINT(WM_MOUSEMOVE), point, buttons: MK_LBUTTON) }
    private func release(_ point: (Int32, Int32)) { send(UINT(WM_LBUTTONUP), point, buttons: 0) }

    private func send(_ message: UINT, _ point: (Int32, Int32), buttons: Int32) {
        var screen = POINT(x: point.0, y: point.1)
        ClientToScreen(root, &screen)
        let target = GetCapture() ?? deepest(at: screen)
        var client = screen
        ScreenToClient(target, &client)
        let lParam = LPARAM(UInt16(bitPattern: Int16(client.x))) | (LPARAM(UInt16(bitPattern: Int16(client.y))) << 16)
        SendMessageW(target, message, WPARAM(buttons), lParam)
        pump()
    }

    /// The window Windows sends a click at `screen` to.
    private func deepest(at screen: POINT) -> HWND {
        if let hit = WindowFromPoint(screen), hit == window || IsChild(window, hit) { return hit }
        var parent: HWND = window
        while true {
            var client = screen
            ScreenToClient(parent, &client)
            guard let child = ChildWindowFromPointEx(parent, client, UINT(CWP_SKIPINVISIBLE)), child != parent else {
                return parent
            }
            parent = child
        }
    }

    private func texts() -> [String] { descendants(of: root).map(windowText).filter { !$0.isEmpty } }

    // MARK: The redraw test

    /// The dragged view's text and Canvas change at every step, and a child
    /// comes and goes: the drag goes on, the newest handlers are called, and
    /// the window shows each step during the drag.
    func testTheDragGoesOnWhileTheViewRedraws() throws {
        let log = Log()
        try show(Redrawing(log: log))
        press((50, 50))
        for step in 1...4 {
            move((50 + Int32(step) * 10, 50))
            XCTAssertEqual(log.changed.last.map { Double($0.width) }, Double(step * 10), "onChanged at step \(step)")
            XCTAssertTrue(texts().contains("x \(step * 10)"), "the text during the drag at step \(step): \(texts())")
            XCTAssertEqual(log.drawn, Double(step * 10), "the canvas during the drag at step \(step)")
            XCTAssertEqual(texts().contains("child"), step % 2 == 1, "the child at step \(step)")
            XCTAssertEqual(log.handlerVersions.last, step - 1, "the newest handlers at step \(step)")
        }
        release((90, 50))
        XCTAssertEqual(log.ended.map { Double($0.width) }, [40], "onEnded once, at the release")
    }

    /// A real click moves focus, and a focus change holds full rebuilds
    /// until the release so a pressed button keeps its click. A drag that
    /// has the press ends that hold: the window shows each step.
    func testTheDragRedrawsAfterAClickThatMovedFocus() throws {
        let log = Log()
        try show(Redrawing(log: log))
        let hosts = descendants(of: window).compactMap(win32ViewHost(ofContainer:))
        XCTAssertFalse(hosts.isEmpty, "the view's host")
        defer { winEndMouseReleaseHold() }
        hosts.forEach { winHoldFullRebuildsUntilMouseRelease($0, watchingTheButton: false) }
        press((50, 50))
        for step in 1...3 {
            move((50 + Int32(step) * 10, 50))
            XCTAssertTrue(texts().contains("x \(step * 10)"), "the text during the drag at step \(step): \(texts())")
            XCTAssertEqual(log.drawn, Double(step * 10), "the canvas during the drag at step \(step)")
        }
        release((80, 50))
        XCTAssertEqual(log.ended.map { Double($0.width) }, [30])
    }

    // MARK: A child rebuilt alone

    /// A child with its own state inside a drag rebuilds alone, with new
    /// windows: a press on them still starts the drag.
    func testAPressOnAChildRebuiltAloneStartsTheDrag() throws {
        let events = Events()
        let counter = Counter()
        try show(CounterPad(counter: counter).frame(width: 200, height: 120)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { events.log.append(describe("changed", $0)) }
                .onEnded { events.log.append(describe("ended", $0)) }))
        let (x, y) = try childCenter()
        let before = windowAt((x, y))
        counter.n += 1
        pump()
        XCTAssertTrue(texts().contains("child 1"), "the child rebuilt: \(texts())")
        XCTAssertNotEqual(windowAt((x, y)), before, "the child has new windows")
        press((x, y))
        move((x + 10, y))
        release((x + 10, y))
        XCTAssertEqual(events.log.map { $0.components(separatedBy: " at ")[0] },
                       ["changed 0,0", "changed 10,0", "ended 10,0"])
    }

    /// The same for a tap around the child.
    func testAPressOnAChildRebuiltAloneIsATap() throws {
        let events = Events()
        let counter = Counter()
        try show(CounterPad(counter: counter).frame(width: 200, height: 120)
            .onTapGesture { events.log.append("tap") })
        let (x, y) = try childCenter()
        let before = windowAt((x, y))
        counter.n += 1
        pump()
        XCTAssertNotEqual(windowAt((x, y)), before, "the child has new windows")
        press((x, y))
        release((x, y))
        XCTAssertEqual(events.log, ["tap"])
    }

    /// A lazy row built on scroll, inside a tap around the stack.
    func testAPressOnALazyRowBuiltOnScrollIsATap() throws {
        let events = Events()
        try show(ScrollView {
            LazyVStack(spacing: 0) {
                // The Color takes the click: a Text lets it through to its parent.
                ForEach(0..<200, id: \.self) { i in ZStack { Color.gray; Text("row \(i)") }.frame(height: 30) }
            }
        }
        .frame(width: 200, height: 150)
        .onTapGesture { events.log.append("tap") })
        let built = Set(texts())
        let scroll = try XCTUnwrap(descendants(of: root).first { className($0) == "SwiftUIScrollView" })
        for _ in 0..<5 {
            SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0)
            pump()
        }
        var scrollRect = RECT()
        GetWindowRect(scroll, &scrollRect)
        let row = try XCTUnwrap(descendants(of: root).first { hwnd in
            var rect = RECT()
            GetWindowRect(hwnd, &rect)
            let text = windowText(hwnd)
            return text.hasPrefix("row ") && !built.contains(text) && IsWindowVisible(hwnd)
                && rect.top >= scrollRect.top && rect.bottom <= scrollRect.bottom
        }, "a row built on scroll, in view")
        let (x, y) = center(of: row)
        press((x, y))
        release((x, y))
        XCTAssertEqual(events.log, ["tap"], "a click on \(windowText(row))")
    }

    private func childCenter() throws -> (Int32, Int32) {
        center(of: try XCTUnwrap(descendants(of: root).first { windowText($0).hasPrefix("child ") }, "the child"))
    }

    private func windowAt(_ point: (Int32, Int32)) -> HWND {
        var screen = POINT(x: point.0, y: point.1)
        ClientToScreen(root, &screen)
        return deepest(at: screen)
    }

    // MARK: Rules

    func testDistanceZeroBeginsWithThePress() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0))
        press((20, 30))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30"], "onChanged at once, with no translation")
        move((25, 30))
        release((25, 30))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30", "changed 5,0 at 25,30", "ended 5,0 at 25,30"])
    }

    /// Windows sends a move at the same point after each full rebuild.
    func testAMoveToTheSamePointCallsNothing() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0))
        press((20, 30))
        move((20, 30))
        move((25, 30))
        move((25, 30))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30", "changed 5,0 at 25,30"])
    }

    func testAClickWithoutMovingAtDistanceZeroCallsBoth() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0))
        press((20, 30))
        release((20, 30))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30", "ended 0,0 at 20,30"])
    }

    func testDistanceTenBeginsAtTenWithTheWholeTranslation() throws {
        let events = Events()
        try show(Pad(events: events, distance: 10))
        press((20, 30))
        move((26, 30))
        XCTAssertEqual(events.log, [], "under the distance")
        move((32, 30))
        XCTAssertEqual(events.log, ["changed 12,0 at 32,30"])
        move((24, 30))
        XCTAssertEqual(events.log.last, "changed 4,0 at 24,30", "back under the distance, the drag goes on")
        release((24, 30))
        XCTAssertEqual(events.log.last, "ended 4,0 at 24,30")
    }

    func testReleasedBeforeTheDistanceCallsNeither() throws {
        let events = Events()
        try show(Pad(events: events, distance: 10))
        press((20, 30))
        move((25, 30))
        release((25, 30))
        XCTAssertEqual(events.log, [])
    }

    func testMovingFarEnoughOnlyWithTheReleaseCallsOnlyOnEnded() throws {
        let events = Events()
        try show(Pad(events: events, distance: 10))
        press((20, 30))
        release((40, 30))
        XCTAssertEqual(events.log, ["ended 20,0 at 40,30"])
    }

    /// Outside the view, with negative locations too.
    func testTheDragGoesOnOutsideTheView() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0))
        press((20, 30))
        move((-15, 250))
        release((-15, 250))
        XCTAssertEqual(events.log.suffix(2), ["changed -35,220 at -15,250", "ended -35,220 at -15,250"])
    }

    /// Locations are in the view's own coordinates.
    func testLocationsAreInTheViewsCoordinates() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0).padding(.leading, 40).padding(.top, 20))
        press((60, 50))
        release((60, 50))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30", "ended 0,0 at 20,30"])
    }

    func testAButtonInsideKeepsItsClickUpToFourPoints() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0, inner: .button))
        let (x, y) = try center(of: XCTUnwrap(descendants(of: root).first(where: isButton), "the button"))
        press((x, y))
        move((x + 4, y))
        release((x + 4, y))
        XCTAssertEqual(events.log, ["button"], "a click, no drag")
    }

    func testFromFivePointsAButtonInsideIsADragFromTranslationZero() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0, inner: .button))
        let (x, y) = try center(of: XCTUnwrap(descendants(of: root).first(where: isButton), "the button"))
        press((x, y))
        XCTAssertEqual(events.log, [], "the button has the press")
        move((x + 5, y))
        release((x + 5, y))
        XCTAssertEqual(events.log.map { $0.components(separatedBy: " at ")[0] },
                       ["changed 0,0", "changed 5,0", "ended 5,0"], "the button isn't called")
    }

    func testATapInsideKeepsItsClickAndLosesItToADrag() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0, inner: .tap))
        let tapped = try XCTUnwrap(descendants(of: root).first { win32TapGestureSequence(of: $0) != nil }, "the tap")
        let (x, y) = center(of: tapped)
        press((x, y))
        move((x + 3, y))
        release((x + 3, y))
        XCTAssertEqual(events.log, ["tap"])
        events.log = []
        press((x, y))
        move((x + 6, y))
        release((x + 6, y))
        XCTAssertEqual(events.log.map { $0.components(separatedBy: " at ")[0] },
                       ["changed 0,0", "changed 6,0", "ended 6,0"])
    }

    func testATapAroundADragAtDistanceZeroLosesTheClick() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0).onTapGesture { events.log.append("tap") })
        press((20, 30))
        release((20, 30))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30", "ended 0,0 at 20,30"])
    }

    func testATapAroundADragAtDistanceTenKeepsAClick() throws {
        let events = Events()
        try show(Pad(events: events, distance: 10).onTapGesture { events.log.append("tap") })
        press((20, 30))
        release((20, 30))
        XCTAssertEqual(events.log, ["tap"])
    }

    func testTheInnerDragGoesFirst() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0).padding(10)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in events.log.append("outer") }))
        press((30, 40))
        move((40, 40))
        release((40, 40))
        XCTAssertFalse(events.log.contains("outer"), "\(events.log)")
        XCTAssertEqual(events.log.count, 3)
    }

    /// Two drags at one path (`AnyView(AnyView(x).gesture(a)).gesture(b)`),
    /// each rebuilding the whole view at every step: after a rebuild the
    /// press still goes to the inner one, not to the outer one's handlers.
    func testANestedDragKeepsThePressThroughRebuilds() throws {
        let events = Events()
        try show(NestedDrags(events: events))
        press((50, 50))
        for step in 1...4 { move((50 + Int32(step) * 10, 50)) }
        release((90, 50))
        XCTAssertEqual(events.log, ["in", "in", "in", "in", "in"], "\(events.log)")
    }

    /// A drag released outside the window is over: a press and a move
    /// elsewhere afterwards call nothing.
    func testAfterADragReleasedOutsideAPressElsewhereCallsNothing() throws {
        let log = Log()
        try show(VStack(alignment: .leading, spacing: 0) {
            Redrawing(log: log)
            Color.gray.frame(width: 300, height: 100)
        })
        press((50, 50))
        move((80, 50))
        move((900, 50))
        release((900, 50))
        XCTAssertEqual(log.ended.count, 1, "onEnded at the release outside")
        let changed = log.changed.count
        press((50, 250))
        move((60, 260))
        release((60, 260))
        XCTAssertEqual(log.changed.count, changed, "a press on the gray isn't the drag: \(log.changed)")
        XCTAssertEqual(log.ended.count, 1)
    }

    /// A real press whose release never comes (the button let go outside
    /// the window, where Windows may not send it): once the button is up,
    /// the drag ends there, with onEnded, and the next press elsewhere
    /// isn't the drag.
    func testADragWhoseReleaseIsLostEndsWhenTheButtonIsUp() throws {
        var buttonDown = true
        let saved = win32LeftButtonIsDown
        win32LeftButtonIsDown = { buttonDown }
        defer { win32LeftButtonIsDown = saved }
        let log = Log()
        try show(VStack(alignment: .leading, spacing: 0) {
            Redrawing(log: log)
            Color.gray.frame(width: 300, height: 100)
        })
        press((50, 50))
        move((80, 50))
        // The button goes up; no WM_LBUTTONUP arrives.
        buttonDown = false
        for _ in 0..<10 { pump(); Sleep(20) }
        XCTAssertEqual(log.ended.count, 1, "onEnded once the button is up")
        XCTAssertNil(GetCapture(), "the capture is let go")
        let changed = log.changed.count
        press((50, 250))
        move((60, 260))
        release((60, 260))
        XCTAssertEqual(log.changed.count, changed, "a press on the gray isn't the drag")
    }

    /// The outer one gets a click the inner one doesn't take, at the release.
    func testTheOuterDragGetsAClickTheInnerDoesNotTake() throws {
        let events = Events()
        try show(Pad(events: events, distance: 10).padding(10)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { events.log.append("outer changed \(Int($0.translation.width))") }
                .onEnded { events.log.append("outer ended \(Int($0.translation.width))") }))
        press((30, 40))
        XCTAssertEqual(events.log, [], "nothing at the press")
        release((30, 40))
        XCTAssertEqual(events.log, ["outer changed 0", "outer ended 0"])
    }

    func testLostCaptureEndsTheDragWithoutOnEnded() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0))
        press((20, 30))
        move((30, 30))
        let other = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW),
                                    0, 0, 100, 100, nil, nil, GetModuleHandleW(nil)!, nil)!
        defer { DestroyWindow(other) }
        SetCapture(other)
        ReleaseCapture()
        move((40, 30))
        release((40, 30))
        XCTAssertEqual(events.log, ["changed 0,0 at 20,30", "changed 10,0 at 30,30"])
        XCTAssertNil(win32CurrentDragPress)
    }

    func testADisabledDragDoesNothing() throws {
        let events = Events()
        try show(Pad(events: events, distance: 0).disabled(true))
        press((20, 30))
        move((40, 30))
        release((40, 30))
        XCTAssertEqual(events.log, [])
    }

    func testTheDragGoesOnWhenItsViewGoesAway() throws {
        let events = Events()
        try show(Disappearing(events: events))
        press((20, 30))
        move((60, 30))
        XCTAssertFalse(texts().contains("pad"), "the view went away: \(texts())")
        move((70, 30))
        release((70, 30))
        XCTAssertEqual(events.log.suffix(2), ["changed 50,0 at 70,30", "ended 50,0 at 70,30"])
    }

    private func center(of hwnd: HWND) -> (Int32, Int32) {
        var rect = RECT()
        GetWindowRect(hwnd, &rect)
        var point = POINT(x: (rect.left + rect.right) / 2, y: (rect.top + rect.bottom) / 2)
        ScreenToClient(root, &point)
        return (point.x, point.y)
    }
}

// MARK: - Fixtures

private final class Log {
    var changed: [CGSize] = []
    var ended: [CGSize] = []
    var drawn: Double = -1
    /// The render each called handler came from.
    var handlerVersions: [Int] = []
}

private struct Redrawing: View {
    let log: Log
    @State var x = 0.0
    @State var renders = 0

    var body: some View {
        let version = Int(x / 10)
        VStack(spacing: 4) {
            Text("x \(Int(x))")
            Canvas(width: 100, height: 40) { _, _, _ in log.drawn = x }
            if version % 2 == 1 { Text("child") }
            Spacer()
        }
        .frame(width: 300, height: 200)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                log.handlerVersions.append(version)
                log.changed.append(value.translation)
                x = value.translation.width
            }
            .onEnded { log.ended.append($0.translation) })
    }
}

final class DragCounter: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var n = 0
}
private typealias Counter = DragCounter

/// The child at the top left has its own host: a change of `counter`
/// rebuilds it alone.
private struct CounterPad: View {
    let counter: Counter
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CounterChild(counter: counter)
            Spacer()
        }
    }
}

private struct CounterChild: View {
    @ObservedObject var counter: Counter
    var body: some View {
        // A change of shape: the host builds new windows, not the same ones
        // updated in place.
        ZStack {
            if counter.n.isMultiple(of: 2) { Color.green } else { Color.blue.padding(1) }
            Text("child \(counter.n)")
        }.frame(width: 100, height: 60)
    }
}

private final class Events {
    var log: [String] = []
}

private func describe(_ kind: String, _ value: DragGestureValue) -> String {
    func n(_ v: Double) -> String { String(Int(v.rounded())) }
    return "\(kind) \(n(value.translation.width)),\(n(value.translation.height)) at \(n(value.location.x)),\(n(value.location.y))"
}

private func describe(_ kind: String, _ value: DragGesture.Value) -> String {
    describe(kind, DragGestureValue(
        startLocation: (Double(value.startLocation.x), Double(value.startLocation.y)),
        location: (Double(value.location.x), Double(value.location.y)),
        translation: (Double(value.translation.width), Double(value.translation.height))))
}

/// A 200 x 120 pad with a drag; inside it, a button or a tap at the top
/// left.
private struct Pad: View {
    enum Inner { case none, button, tap }
    let events: Events
    let distance: Double
    var inner: Inner = .none

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch inner {
            case .none: Text("pad")
            case .button: Button("Inner") { events.log.append("button") }.padding(20)
            case .tap: Color.blue.frame(width: 60, height: 60).onTapGesture { events.log.append("tap") }
            }
            Spacer()
        }
        .frame(width: 200, height: 120)
        .gesture(DragGesture(minimumDistance: distance)
            .onChanged { events.log.append(describe("changed", $0)) }
            .onEnded { events.log.append(describe("ended", $0)) })
    }
}

/// The pad goes away at the first step of its drag.
private struct Disappearing: View {
    let events: Events
    @State var shown = true
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if shown {
                ZStack { Color.gray; Text("pad") }
                    .frame(width: 200, height: 120)
                    .onDrag(minimumDistance: 0, onChanged: { value in
                        events.log.append(describe("changed", value))
                        if value.translation.width > 0 { shown = false }
                    }, onEnded: { events.log.append(describe("ended", $0)) })
            } else {
                Text("gone")
            }
            Spacer()
        }
    }
}

/// Window content as an app has it, top-leading in a stretched root.
private struct NestedDrags: View {
    let events: Events
    @State private var steps = 0

    var body: some View {
        AnyView(AnyView(Color.gray.frame(width: 200, height: 100).overlay(Text("step \(steps)")))
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in events.log.append("in"); steps += 1 }))
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in events.log.append("out"); steps += 1 })
    }
}

private struct TopLeading<Content: View>: View {
    let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) { content; Spacer() }
            Spacer()
        }
    }
}

/// As a real root window: rebuilds and deferred actions.
private let rootProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue().rebuild()
        return 0
    }
    if uMsg == WM_SWIFTUI_INVOKE {
        dispatchInvoke(lParam: lParam)
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

private func pump() {
    var msg = MSG()
    for _ in 0..<4 {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    }
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result.append(contentsOf: descendants(of: c))
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func className(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func isButton(_ hwnd: HWND) -> Bool {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return win32TakesClicks(hwnd) || String(decodingCString: buffer, as: UTF16.self) == "Button"
}

private func windowText(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}
