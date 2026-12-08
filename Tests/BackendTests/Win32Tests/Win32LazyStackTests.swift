import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #287 phase 1: a LazyVStack in a vertical ScrollView is virtualized. It
// builds only the rows in the viewport plus overscan; a row's views appear
// when it's built and disappear when it scrolls out, in pairs; a row's
// @State survives scrolling out and back and parent rebuilds; a parent
// rebuild doesn't make visible rows appear again.

// MARK: - Harness

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILazyStackTest".utf16) + [0]

private func testContext() -> RenderContext {
    if testWindow == nil {
        testHInstance = GetModuleHandleW(nil)!
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = testHInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, testHInstance, nil)
        }
        SetWindowSubclass(testWindow, lazyStackTestProc, 95, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let lazyStackTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// Dispatches messages for at least `timeoutMs`, and on until the queue is
/// empty (a rebuild can take longer than that and post the actions it
/// produced), but never past `limitMs`: the time is checked between
/// messages too, so a loop ends the pump instead of hanging.
private func pump(timeoutMs: DWORD = 30, limitMs: DWORD = 3000) {
    let start = GetTickCount()
    var msg = MSG()
    var idle = false
    repeat {
        idle = true
        while (GetTickCount() - start) < limitMs,
              PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            idle = false
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < limitMs
        && (!idle || (GetTickCount() - start) < timeoutMs)
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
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

private func texts(in root: HWND) -> [String] {
    descendants(of: root).filter { className(of: $0) == "Static" }.map(windowText)
}

private func scrollView(in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { className(of: $0) == "SwiftUIScrollView" })
}

private func lazyStack(in root: HWND) throws -> Win32LazyStackState {
    try XCTUnwrap(([root] + descendants(of: root)).lazy.compactMap(winLazyStackState(of:)).first,
                  "no virtualized LazyVStack")
}

private func scrollPosition(_ scroll: HWND) -> Int32 {
    GetScrollPos(scroll, INT(SB_VERT))
}

private func send(_ scroll: HWND, _ code: Int32) {
    SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(code), 0)
}

/// Page down until the end, pumping now and then (each build and destroy
/// posts its actions).
private func pageToEnd(_ scroll: HWND) {
    var last: Int32 = -1
    var pages = 0
    while pages < 2000 {
        send(scroll, SB_PAGEDOWN)
        let pos = scrollPosition(scroll)
        if pos == last { break }
        last = pos
        pages += 1
        if pages % 10 == 0 { pump(timeoutMs: 5) }
    }
    pump()
}

private func pageToTop(_ scroll: HWND) {
    var last: Int32 = -1
    var pages = 0
    while pages < 2000 {
        send(scroll, SB_PAGEUP)
        let pos = scrollPosition(scroll)
        if pos == last { break }
        last = pos
        pages += 1
        if pages % 10 == 0 { pump(timeoutMs: 5) }
    }
    pump()
}

/// Render `view` and lay it out at 400 x 300.
private func show<V: View>(_ view: V) throws -> HWND {
    let root = try XCTUnwrap(winRenderView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
    pump()
    return root
}

// MARK: - Probe and views

private enum Event: Equatable {
    case appear(Int)
    case disappear(Int)
}

private final class Probe {
    var events: [Event] = []
    var items: Binding<[Item]>!
    var tick: Binding<Int>!
    var counters: [Int: Binding<Int>] = [:]
    var tabEvents: [String] = []

    func appeared(_ id: Int) -> Int { events.filter { $0 == .appear(id) }.count }
    func disappeared(_ id: Int) -> Int { events.filter { $0 == .disappear(id) }.count }
    var disappearIDs: [Int] {
        events.compactMap { if case .disappear(let id) = $0 { return id } else { return nil } }
    }

    /// Every id's events alternate, starting with appear; returns the ids
    /// whose views are appeared at the end.
    func checkPaired(file: StaticString = #filePath, line: UInt = #line) -> Set<Int> {
        var shown: [Int: Bool] = [:]
        for event in events {
            switch event {
            case .appear(let id):
                XCTAssertNotEqual(shown[id], true, "row \(id) appeared twice in a row", file: file, line: line)
                shown[id] = true
            case .disappear(let id):
                XCTAssertEqual(shown[id], true, "row \(id) disappeared without appearing", file: file, line: line)
                shown[id] = false
            }
        }
        return Set(shown.filter(\.value).keys)
    }
}

private struct Item: Identifiable {
    let id: Int
}

private struct Row: View {
    let probe: Probe
    let id: Int
    var body: some View {
        Text("row \(id)")
            .onAppear { probe.events.append(.appear(id)) }
            .onDisappear { probe.events.append(.disappear(id)) }
    }
}

/// A row with state of its own.
private struct CounterRow: View {
    let probe: Probe
    let id: Int
    @State var count = 0
    var body: some View {
        let _ = { probe.counters[id] = $count }()
        Text("counter \(id): \(count)")
            .onAppear { probe.events.append(.appear(id)) }
            .onDisappear { probe.events.append(.disappear(id)) }
    }
}

private struct Feed: View {
    let probe: Probe
    var count = 1000
    var stateful = false
    @State var items: [Item] = []
    @State var tick = 0
    var body: some View {
        let _ = { probe.items = $items; probe.tick = $tick }()
        VStack {
            Text("tick \(tick)")
            ScrollView {
                LazyVStack(items.isEmpty ? (0..<count).map(Item.init) : items) { item in
                    if stateful {
                        CounterRow(probe: probe, id: item.id)
                    } else {
                        Row(probe: probe, id: item.id)
                    }
                }
            }
        }
    }
}

/// Without a host: the rows belong to the stack.
private struct PlainFeed: View {
    let probe: Probe
    var body: some View {
        ScrollView {
            LazyVStack((0..<500).map(Item.init)) { item in Row(probe: probe, id: item.id) }
        }
    }
}

final class LazyModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var name = "shared"
}

private struct LazyTagKey: EnvironmentKey {
    static let defaultValue = "missing"
}

extension EnvironmentValues {
    fileprivate var lazyTag: String {
        get { self[LazyTagKey.self] }
        set { self[LazyTagKey.self] = newValue }
    }
}

private struct EnvRow: View {
    let id: Int
    @EnvironmentObject var model: LazyModel
    @Environment(\.lazyTag) var tag
    var body: some View {
        Text("env \(id) \(model.name) \(tag)")
    }
}

private struct EnvFeed: View {
    let model: LazyModel
    @State var tick = 0
    var body: some View {
        ScrollView {
            LazyVStack((0..<300).map(Item.init)) { item in EnvRow(id: item.id) }
        }
        .environment(\.lazyTag, "outer")
        .environmentObject(model)
    }
}

private struct FieldRow: View {
    let probe: Probe
    let id: Int
    var body: some View {
        TextField("field \(id)", text: Binding(get: { "" }, set: { _ in }))
            .onAppear { probe.events.append(.appear(id)) }
            .onDisappear { probe.events.append(.disappear(id)) }
    }
}

private struct FieldFeed: View {
    let probe: Probe
    @State var tick = 0
    var body: some View {
        ScrollView {
            LazyVStack((0..<300).map(Item.init)) { item in FieldRow(probe: probe, id: item.id) }
        }
    }
}

private struct TabRow: View {
    let probe: Probe
    let id: Int
    var body: some View {
        TabView {
            Tab("A") {
                Text("a \(id)")
                    .onAppear { probe.tabEvents.append("appear a\(id)") }
                    .onDisappear { probe.tabEvents.append("disappear a\(id)") }
            }
            Tab("B") {
                Text("b \(id)")
                    .onAppear { probe.tabEvents.append("appear b\(id)") }
                    .onDisappear { probe.tabEvents.append("disappear b\(id)") }
            }
        }
    }
}

private struct TabFeed: View {
    let probe: Probe
    @State var tick = 0
    var body: some View {
        ScrollView {
            LazyVStack((0..<200).map(Item.init)) { item in TabRow(probe: probe, id: item.id) }
        }
    }
}

private struct UnscrolledFeed: View {
    let probe: Probe
    @State var tick = 0
    var body: some View {
        LazyVStack((0..<50).map(Item.init)) { item in Row(probe: probe, id: item.id) }
    }
}

// MARK: - Tests

final class Win32LazyStackTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// 1,000 rows: only about a viewport plus overscan are built, and
    /// their views appeared.
    func testOnlyViewportRowsAreBuilt() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe))
        let stack = try lazyStack(in: root)
        let built = stack.builtIndices
        XCTAssertGreaterThan(built.count, 5)
        XCTAssertLessThan(built.count, 60, "built \(built.count) of 1000 rows")
        XCTAssertEqual(built.first, 0)
        XCTAssertEqual(probe.checkPaired(), Set(built))
        XCTAssertEqual(probe.events.count, built.count, "onAppear count doesn't match the rows built")
    }

    /// Scrolling to the end and back: every row's onDisappear follows its
    /// onAppear, the last rows were built, and what's appeared at the end
    /// is what's built.
    func testScrollToEndAndBackIsBalanced() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe))
        let scroll = try scrollView(in: root)
        pageToEnd(scroll)
        let stack = try lazyStack(in: root)
        XCTAssertTrue(stack.builtIndices.contains(999), "the last row isn't built at the end")
        XCTAssertFalse(stack.builtIndices.contains(0))
        XCTAssertEqual(probe.appeared(999), 1)
        XCTAssertEqual(probe.disappeared(0), 1)
        pageToTop(scroll)
        XCTAssertTrue(stack.builtIndices.contains(0))
        XCTAssertEqual(probe.appeared(0), 2)
        XCTAssertEqual(probe.disappeared(999), 1)
        XCTAssertEqual(probe.checkPaired(), Set(stack.builtIndices))
        XCTAssertLessThan(stack.builtIndices.count, 60)
    }

    /// Rendered outside any host's pass, the rows belong to the stack; the
    /// same pairing holds.
    func testScrollWithoutHostIsBalanced() throws {
        let probe = Probe()
        let root = try show(PlainFeed(probe: probe))
        let scroll = try scrollView(in: root)
        pageToEnd(scroll)
        pageToTop(scroll)
        let stack = try lazyStack(in: root)
        XCTAssertEqual(probe.appeared(499), 1)
        XCTAssertEqual(probe.checkPaired(), Set(stack.builtIndices))
        DestroyWindow(root)
        pump()
        XCTAssertEqual(probe.checkPaired(), [], "rows still appeared after their window closed")
    }

    /// A row's @State survives scrolling out and back, and a parent
    /// rebuild.
    func testRowStateSurvivesScrollingAndParentRebuild() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe, stateful: true))
        let scroll = try scrollView(in: root)
        try XCTUnwrap(probe.counters[0]).wrappedValue = 5
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"))
        pageToEnd(scroll)
        XCTAssertFalse(texts(in: root).contains("counter 0: 5"), "row 0 wasn't destroyed")
        pageToTop(scroll)
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"), "row 0 lost its state scrolling out and back")
        probe.tick.wrappedValue += 1
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"))
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"), "row 0 lost its state in a parent rebuild")
        _ = probe.checkPaired()
    }

    /// A list far taller than 32,767 px, the farthest Windows places a
    /// child window: the scroll view runs in virtual mode, and at the end
    /// the last row is built and inside the visible area (#287).
    func testListTallerThanWindowLimitShowsItsLastRow() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe, count: 10_000))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(winScrollViewState(of: scroll)?.isVirtual, true, "not in virtual mode")

        send(scroll, SB_BOTTOM)
        pump()
        // The bottom moves as rows get measured; settle on it.
        send(scroll, SB_BOTTOM)
        pump()
        XCTAssertGreaterThan(scrollPosition(scroll), 32_767, "the list isn't taller than the window limit")
        XCTAssertTrue(try lazyStack(in: root).builtIndices.contains(9_999), "the last row isn't built")

        let last = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == "row 9999" })
        var rowRect = RECT(), viewRect = RECT()
        GetWindowRect(last, &rowRect)
        GetClientRect(scroll, &viewRect)
        var origin = POINT(x: 0, y: 0)
        ClientToScreen(scroll, &origin)
        XCTAssertGreaterThanOrEqual(rowRect.top, origin.y, "the last row is above the visible area")
        XCTAssertLessThanOrEqual(rowRect.bottom, origin.y + viewRect.bottom, "the last row is below the visible area")
        _ = probe.checkPaired()
    }

    /// A parent rebuild with unchanged data: the visible rows neither
    /// disappear nor appear, at the top or scrolled down.
    func testParentRebuildDoesNotRefireRows() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe))
        probe.events = []
        probe.tick.wrappedValue = 1
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"), "the parent didn't rebuild")
        XCTAssertEqual(probe.events, [], "a parent rebuild re-fired the rows' lifecycle")

        let scroll = try scrollView(in: root)
        for _ in 0..<10 { send(scroll, SB_PAGEDOWN) }
        pump()
        let before = try lazyStack(in: root).builtIndices
        probe.events = []
        probe.tick.wrappedValue = 2
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 2"))
        XCTAssertEqual(probe.events, [], "a parent rebuild re-fired the rows' lifecycle, scrolled")
        XCTAssertEqual(try lazyStack(in: root).builtIndices, before)
    }

    /// Removing an item tears its row down once; no other row disappears.
    func testRemovingAnItemTearsItsRowDownOnce() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe, count: 300))
        _ = root
        probe.events = []
        probe.items.wrappedValue = (0..<300).filter { $0 != 1 }.map(Item.init)
        pump()
        XCTAssertEqual(probe.disappearIDs, [1])
        XCTAssertEqual(probe.appeared(1), 0)
        // Rows only come into range (the ones below move up).
        XCTAssertTrue(probe.events.allSatisfy { $0 == .disappear(1) || { if case .appear = $0 { return true }; return false }($0) })
    }

    /// `.environmentObject` and `.environment` above the container reach
    /// rows built on scroll.
    func testEnvironmentReachesRowsBuiltOnScroll() throws {
        let model = LazyModel()
        let root = try show(EnvFeed(model: model))
        XCTAssertTrue(texts(in: root).contains("env 0 shared outer"))
        let scroll = try scrollView(in: root)
        pageToEnd(scroll)
        XCTAssertTrue(texts(in: root).contains("env 299 shared outer"),
                      "a row built on scroll lost the environment: \(texts(in: root).suffix(3))")
    }

    /// A focused TextField's row scrolled out stays alive and focused; once
    /// focus leaves, the next scroll destroys it.
    func testFocusedRowIsPinned() throws {
        let probe = Probe()
        let root = try show(FieldFeed(probe: probe))
        let field = try XCTUnwrap(descendants(of: root).first { className(of: $0) == "Edit" })
        SetFocus(field)
        XCTAssertEqual(GetFocus(), field)
        let scroll = try scrollView(in: root)
        pageToEnd(scroll)
        XCTAssertTrue(IsWindow(field), "the focused row was destroyed")
        XCTAssertEqual(GetFocus(), field)
        XCTAssertEqual(probe.disappeared(0), 0)
        XCTAssertTrue(try lazyStack(in: root).builtIndices.contains(0))

        SetFocus(testWindow)
        send(scroll, SB_LINEUP)
        pump()
        XCTAssertFalse(IsWindow(field), "the row stayed after focus left")
        XCTAssertEqual(probe.disappeared(0), 1)
        _ = probe.checkPaired()
    }

    /// A row with a TabView: the selected tab's view appears and
    /// disappears with the row.
    func testTabViewInRowFollowsTheRow() throws {
        let probe = Probe()
        let root = try show(TabFeed(probe: probe))
        XCTAssertTrue(probe.tabEvents.contains("appear a0"))
        let scroll = try scrollView(in: root)
        pageToEnd(scroll)
        XCTAssertEqual(probe.tabEvents.filter { $0 == "appear a0" }.count, 1)
        XCTAssertEqual(probe.tabEvents.filter { $0 == "disappear a0" }.count, 1)
        XCTAssertTrue(probe.tabEvents.contains("appear a199"))
        // The unselected tab: Win32's TabView builds every tab's page (hidden),
        // so its views follow the row as the selected tab's do; whatever
        // they get, they come in pairs.
        let b0 = probe.tabEvents.filter { $0.hasSuffix(" b0") }
        XCTAssertTrue(b0 == [] || b0 == ["appear b0", "disappear b0"], "\(b0)")
    }

    /// A LazyVStack outside a ScrollView builds every row.
    func testLazyVStackOutsideScrollViewBuildsEveryRow() throws {
        let probe = Probe()
        let root = try show(UnscrolledFeed(probe: probe))
        XCTAssertNil(descendants(of: root).lazy.compactMap(winLazyStackState(of:)).first)
        XCTAssertEqual(Set(probe.events), Set((0..<50).map(Event.appear)))
    }
}

extension Event: Hashable {}

// MARK: - SwiftUI's initializer (#296)

/// `LazyVStack(alignment:spacing:) { ForEach(...) }`, rows with state.
private struct SwiftUIFeed: View {
    let probe: Probe
    var alignment: HorizontalAlignment = .center
    var spacing: Int = 0
    var body: some View {
        ScrollView {
            LazyVStack(alignment: alignment, spacing: spacing) {
                ForEach((0..<1000).map(Item.init)) { item in
                    CounterRow(probe: probe, id: item.id)
                }
            }
        }
    }
}

final class Win32LazyStackSwiftUIInitTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// Only about a screen of rows is built, and a row keeps its state by
    /// its element's id, scrolling out and back.
    func testVirtualizedAndRowStateSurvivesScrolling() throws {
        let probe = Probe()
        let root = try show(SwiftUIFeed(probe: probe))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(winScrollViewState(of: scroll)?.isVirtual, true, "not in virtual mode")
        XCTAssertLessThan(try lazyStack(in: root).builtIndices.count, 60, "every row was built")

        try XCTUnwrap(probe.counters[0]).wrappedValue = 7
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 0: 7"))
        pageToEnd(scroll)
        XCTAssertFalse(texts(in: root).contains("counter 0: 7"), "row 0 wasn't destroyed")
        pageToTop(scroll)
        XCTAssertTrue(texts(in: root).contains("counter 0: 7"), "row 0 lost its state scrolling out and back")
        XCTAssertEqual(probe.checkPaired().count, try lazyStack(in: root).builtIndices.count)
    }

    /// `spacing` goes between rows: the distance from one row to the next
    /// grows by exactly the spacing.
    func testSpacing() throws {
        func pitch(_ spacing: Int) throws -> Int32 {
            let root = try show(SwiftUIFeed(probe: Probe(), spacing: spacing))
            let top0 = try textTop("counter 0: 0", in: root)
            let top1 = try textTop("counter 1: 0", in: root)
            DestroyWindow(root)
            return top1 - top0
        }
        let tight = try pitch(0)
        let spaced = try pitch(12)
        XCTAssertEqual(spaced - tight, px(12, for: try XCTUnwrap(testWindow)))
    }

    /// SwiftUI's grid initializers render every cell (Win32 grids are
    /// eager), each from its `ForEach` element (#296).
    func testSwiftUIGridsRenderTheirCells() throws {
        let vgrid = try show(ScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.fixed(80))], spacing: 4) {
                ForEach((0..<6).map(Item.init)) { Text("v\($0.id)") }
            }
        })
        XCTAssertEqual(Set(texts(in: vgrid).filter { $0.hasPrefix("v") }), Set((0..<6).map { "v\($0)" }))
        DestroyWindow(vgrid)

        let hgrid = try show(LazyHGrid(rows: [GridItem(.flexible()), GridItem(.flexible())]) {
            ForEach((0..<4).map(Item.init)) { Text("h\($0.id)") }
        })
        XCTAssertEqual(Set(texts(in: hgrid).filter { $0.hasPrefix("h") }), Set((0..<4).map { "h\($0)" }))
        DestroyWindow(hgrid)
    }

    /// Rows narrower than the stack are placed by the alignment.
    func testAlignment() throws {
        func left(_ alignment: HorizontalAlignment) throws -> Int32 {
            let root = try show(SwiftUIFeed(probe: Probe(), alignment: alignment))
            let x = try textLeft("counter 0: 0", in: root, relativeTo: try scrollView(in: root))
            DestroyWindow(root)
            return x
        }
        let leading = try left(.leading)
        let center = try left(.center)
        let trailing = try left(.trailing)
        XCTAssertLessThan(leading, center)
        XCTAssertLessThan(center, trailing)
        XCTAssertLessThanOrEqual(leading, 2, "a leading row isn't at the leading edge")
    }
}

private func textWindow(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == text }, "no \"\(text)\"")
}

private func textTop(_ text: String, in root: HWND) throws -> Int32 {
    var r = RECT()
    GetWindowRect(try textWindow(text, in: root), &r)
    return r.top
}

private func textLeft(_ text: String, in root: HWND, relativeTo reference: HWND) throws -> Int32 {
    var r = RECT()
    GetWindowRect(try textWindow(text, in: root), &r)
    var pt = POINT(x: r.left, y: r.top)
    ScreenToClient(reference, &pt)
    return pt.x
}
