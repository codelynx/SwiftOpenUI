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
    var proxy: ScrollViewProxy?
    var expanders: [Int: Binding<Bool>] = [:]
    var suffix: Binding<String>!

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
        // The unselected tab's views never appear (#290).
        XCTAssertFalse(probe.tabEvents.contains { $0.hasSuffix(" b0") }, "\(probe.tabEvents)")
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

    /// SwiftUI's grid initializers render their cells, each from its
    /// `ForEach` element (#296); a short grid shows them all.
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

// MARK: - Lazy grids (#296)

private func lazyGrid(in root: HWND) throws -> Win32LazyGridState {
    try XCTUnwrap(([root] + descendants(of: root)).lazy.compactMap(winLazyGridState(of:)).first, "no lazy grid")
}

/// `hwnd`'s frame in `reference`'s client coordinates.
private func frame(of hwnd: HWND, in reference: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    var origin = POINT(x: r.left, y: r.top)
    ScreenToClient(reference, &origin)
    return RECT(left: origin.x, top: origin.y,
                right: origin.x + r.right - r.left, bottom: origin.y + r.bottom - r.top)
}

private struct GridFeed: View {
    let probe: Probe
    var columns = [GridItem(), GridItem(), GridItem()]
    var spacing = stackDefaultSpacing
    @State var tick = 0
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            Text("tick \(tick)")
            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach((0..<9).map(Item.init)) { CounterRow(probe: probe, id: $0.id) }
            }
        }
    }
}

final class Win32LazyGridTracksTests: XCTestCase {
    private func tracks(_ items: [GridItem], _ available: Int32?, natural: Int32 = 0) -> [Int32] {
        win32GridTracks(items, available: available, natural: natural, px: { Int32($0) })
            .flatMap { [$0.offset, $0.length] }
    }

    func testFlexibleShareTheSpaceLeft() {
        // (300 - 2 * 8) / 3 = 94 r 2: the remainder goes to the first ones.
        XCTAssertEqual(tracks([GridItem(), GridItem(), GridItem()], 300), [0, 95, 103, 95, 206, 94])
        // Clamped to their range; the rest goes to the others.
        XCTAssertEqual(tracks([GridItem(.flexible(maximum: 50), spacing: 0), GridItem()], 300), [0, 50, 50, 250])
        XCTAssertEqual(tracks([GridItem(.flexible(minimum: 200), spacing: 0), GridItem()], 300), [0, 200, 200, 100])
    }

    func testFixedAndCentered() {
        // 60 + 12 + 100 = 172 in 400: centered, starting at 114.
        XCTAssertEqual(tracks([GridItem(.fixed(60), spacing: 12), GridItem(.fixed(100))], 400),
                       [114, 60, 186, 100])
        XCTAssertEqual(tracks([GridItem(.fixed(80), spacing: 0), GridItem()], 300), [0, 80, 80, 220])
    }

    func testAdaptiveFitsAsManyAsItCan() {
        // (300 + 8) / (50 + 8) = 5 tracks of (300 - 4 * 8) / 5 = 53; 297 in all.
        XCTAssertEqual(tracks([GridItem(.adaptive(minimum: 50))], 300),
                       [1, 53, 62, 53, 123, 53, 184, 53, 245, 53])
        // At most `maximum` each: 2 tracks of 60, not 65.
        XCTAssertEqual(tracks([GridItem(.adaptive(minimum: 50, maximum: 60), spacing: 0)], 130),
                       [5, 60, 65, 60])
        // Narrower than its minimum: still one track.
        XCTAssertEqual(tracks([GridItem(.adaptive(minimum: 100))], 60).count, 2)
    }

    func testNaturalTracks() {
        XCTAssertEqual(tracks([GridItem(.fixed(30)), GridItem(), GridItem(.adaptive(minimum: 100))], nil, natural: 70),
                       [0, 30, 38, 70, 116, 100])
    }
}

final class Win32LazyGridLayoutTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func scale(_ points: Double) -> Int32 { px(points, for: testWindow) }

    /// Cells fill the columns in order, each in its column's track.
    func testCellsAreInTheirColumns() throws {
        let columns = [GridItem(alignment: .leading), GridItem(alignment: .leading), GridItem(alignment: .leading)]
        let root = try show(GridFeed(probe: Probe(), columns: columns))
        let grid = try lazyGrid(in: root)
        var client = RECT()
        GetClientRect(grid.hwnd, &client)
        XCTAssertEqual(client.right, 400, "the grid doesn't take the width it's given")
        let expected = win32GridTracks(columns, available: 400, px: scale).map(\.offset)
        for id in 0..<9 {
            let left = try textLeft("counter \(id): 0", in: root, relativeTo: grid.hwnd)
            XCTAssertEqual(left, expected[id % 3], "cell \(id)")
        }
        XCTAssertLessThan(try textTop("counter 0: 0", in: root), try textTop("counter 3: 0", in: root))
        XCTAssertEqual(try textTop("counter 0: 0", in: root), try textTop("counter 2: 0", in: root))
    }

    /// The grid's spacing goes between rows, and a GridItem's after its
    /// column.
    func testSpacing() throws {
        func pitch(_ spacing: Int, columnSpacing: Double) throws -> (rows: Int32, columns: Int32) {
            let columns = [GridItem(.fixed(100), spacing: columnSpacing, alignment: .leading),
                           GridItem(.fixed(100), alignment: .leading)]
            let root = try show(GridFeed(probe: Probe(), columns: columns, spacing: spacing))
            let grid = try lazyGrid(in: root).hwnd
            let rows = try textTop("counter 2: 0", in: root) - textTop("counter 0: 0", in: root)
            let cols = try textLeft("counter 1: 0", in: root, relativeTo: grid)
                - textLeft("counter 0: 0", in: root, relativeTo: grid)
            DestroyWindow(root)
            return (rows, cols)
        }
        let tight = try pitch(0, columnSpacing: 0)
        let spaced = try pitch(12, columnSpacing: 12)
        XCTAssertEqual(spaced.rows - tight.rows, scale(12))
        XCTAssertEqual(spaced.columns - tight.columns, scale(12))
        XCTAssertEqual(tight.columns, scale(100))
    }

    /// A narrow cell goes where its column's alignment says, or the
    /// grid's; a cell that expands fills its column.
    func testAlignment() throws {
        func left(_ alignment: Alignment?, grid gridAlignment: HorizontalAlignment = .center) throws -> Int32 {
            let root = try show(LazyVGrid(columns: [GridItem(.fixed(200), alignment: alignment)],
                                          alignment: gridAlignment) {
                ForEach((0..<1).map(Item.init)) { Text("cell \($0.id)") }
            })
            let grid = try lazyGrid(in: root)
            let x = try textLeft("cell 0", in: root, relativeTo: grid.hwnd)
                - win32GridTracks(grid.gridItems, available: 400, px: scale)[0].offset
            DestroyWindow(root)
            return x
        }
        let leading = try left(.leading)
        let center = try left(.center)
        let trailing = try left(.trailing)
        XCTAssertEqual(leading, 0)
        XCTAssertLessThan(leading, center)
        XCTAssertLessThan(center, trailing)
        XCTAssertEqual(try left(nil, grid: .leading), 0, "the grid's alignment isn't the default")
        XCTAssertEqual(try left(nil, grid: .trailing), trailing)

        let root = try show(LazyVGrid(columns: [GridItem(.fixed(200), alignment: .leading)]) {
            ForEach((0..<1).map(Item.init)) { Text("wide \($0.id)").frame(maxWidth: .infinity) }
        })
        let grid = try lazyGrid(in: root)
        let cell = frame(of: grid.cells[0], in: grid.hwnd)
        XCTAssertEqual(cell.right - cell.left, scale(200), "an expanding cell doesn't fill its column")
    }

    /// A LazyHGrid fills its rows a column at a time.
    func testLazyHGridFillsColumnByColumn() throws {
        let root = try show(LazyHGrid(rows: [GridItem(.fixed(30)), GridItem(.fixed(30))], spacing: 12) {
            ForEach((0..<4).map(Item.init)) { Text("h\($0.id)") }
        })
        let grid = try lazyGrid(in: root).hwnd
        func origin(_ text: String) throws -> RECT { frame(of: try textWindow(text, in: root), in: grid) }
        XCTAssertEqual(try origin("h0").left, try origin("h1").left)
        XCTAssertLessThan(try origin("h0").top, try origin("h1").top)
        XCTAssertEqual(try origin("h0").top, try origin("h2").top)
        XCTAssertGreaterThan(try origin("h2").left, try origin("h0").right + scale(12) - 1)
    }

    /// Narrowing an adaptive grid makes it fewer columns and more rows, and
    /// what's below it moves down.
    func testAdaptiveGridGrowsTallerWhenNarrowed() throws {
        let root = try show(VStack(spacing: 0) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))]) {
                ForEach((0..<12).map(Item.init)) { Text("a\($0.id)") }
            }
            Text("below")
        })
        let wideTop = try textTop("below", in: root)
        SetWindowPos(root, nil, 0, 0, 150, 300, UINT(SWP_NOZORDER | SWP_NOMOVE))
        pump()
        let grid = try lazyGrid(in: root).hwnd
        var client = RECT()
        GetClientRect(grid, &client)
        XCTAssertEqual(client.right, 150)
        XCTAssertGreaterThan(try textTop("below", in: root), wideTop, "the grid didn't grow taller")
        XCTAssertGreaterThanOrEqual(try textTop("below", in: root),
                                    frame(of: try textWindow("a11", in: root), in: root).bottom,
                                    "the text below overlaps the grid")
    }

    /// A cell keeps its @State by its element's id when the parent rebuilds.
    func testCellStateSurvivesParentRebuild() throws {
        let probe = Probe()
        let root = try show(GridFeed(probe: probe))
        try XCTUnwrap(probe.counters[4]).wrappedValue = 7
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 4: 7"))
        probe.tick.wrappedValue += 1
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"), "the parent didn't rebuild")
        XCTAssertTrue(texts(in: root).contains("counter 4: 7"), "the cell lost its state")
    }
}

// MARK: - List (#287 phase 2)

/// A List of 1,000 stateful rows, with a static row above them.
private struct ListFeed: View {
    let probe: Probe
    var count = 1000
    var body: some View {
        List {
            Text("header")
            ForEach((0..<count).map(Item.init)) { item in
                CounterRow(probe: probe, id: item.id)
            }
        }
    }
}

/// A short List with sections: every row shows.
private struct SectionedList: View {
    var body: some View {
        List {
            Section("First") {
                Text("one")
                Text("two")
            }
            Section("Second") {
                ForEach(["three", "four"], id: \.self) { Text($0) }
            }
        }
    }
}

final class Win32LazyListTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// A List is lazy, as in SwiftUI: its scroll view runs in virtual mode,
    /// only about a screen of rows is built, and their views appeared.
    func testListBuildsOnlyVisibleRows() throws {
        let probe = Probe()
        let root = try show(ListFeed(probe: probe))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(winScrollViewState(of: scroll)?.isVirtual, true, "List isn't in virtual mode")
        let built = try lazyStack(in: root).builtIndices
        XCTAssertGreaterThan(built.count, 5)
        XCTAssertLessThan(built.count, 60, "built \(built.count) of 1001 rows")
        XCTAssertTrue(texts(in: root).contains("header"))
        // Row 0 is the header; the counters are rows 1...
        XCTAssertEqual(probe.checkPaired().count, built.count - 1)
    }

    /// Scrolling to the end and back is balanced, the last row is built,
    /// and a row keeps its state by its element's id.
    func testListScrollingIsBalancedAndKeepsRowState() throws {
        let probe = Probe()
        let root = try show(ListFeed(probe: probe))
        let scroll = try scrollView(in: root)

        try XCTUnwrap(probe.counters[0]).wrappedValue = 5
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"))

        send(scroll, SB_BOTTOM)
        pump()
        send(scroll, SB_BOTTOM)
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 999: 0"), "the last row isn't built")
        XCTAssertFalse(texts(in: root).contains("counter 0: 5"), "row 0 wasn't destroyed")

        pageToTop(scroll)
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"), "row 0 lost its state")
        XCTAssertEqual(probe.checkPaired().count, try lazyStack(in: root).builtIndices.count - 1)
    }

    /// Rows are leading-aligned across the width, as before.
    func testListRowsAreLeadingAligned() throws {
        let root = try show(ListFeed(probe: Probe(), count: 3))
        let scroll = try scrollView(in: root)
        let header = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == "header" })
        let row = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == "counter 2: 0" })
        for hwnd in [header, row] {
            var rect = RECT()
            GetWindowRect(hwnd, &rect)
            var origin = POINT(x: 0, y: 0)
            ClientToScreen(scroll, &origin)
            XCTAssertLessThanOrEqual(rect.left - origin.x, 2, "\(windowText(of: hwnd)) isn't at the leading edge")
        }
    }

    /// Sections still render their headers and rows.
    func testSectionedListShowsEveryRow() throws {
        let root = try show(SectionedList())
        let shown = Set(texts(in: root))
        for text in ["one", "two", "three", "four"] {
            XCTAssertTrue(shown.contains(text), "\(text) is missing from \(shown.sorted())")
        }
    }
}

// MARK: - Virtualized LazyVGrid (#287 phase 2)

/// A grid of 3,000 stateful cells in three columns, with a static line
/// above it in the same host.
private struct GridScrollFeed: View {
    let probe: Probe
    var columns = [GridItem(), GridItem(), GridItem()]
    var count = 3000
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach((0..<count).map(Item.init)) { CounterRow(probe: probe, id: $0.id) }
            }
        }
    }
}

final class Win32LazyGridVirtualizationTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// In a vertical ScrollView, a LazyVGrid runs in virtual mode: only
    /// about a screen of lines is built, whole lines, from the top, and
    /// their views appeared.
    func testOnlyVisibleLinesAreBuilt() throws {
        let probe = Probe()
        let root = try show(GridScrollFeed(probe: probe))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(winScrollViewState(of: scroll)?.isVirtual, true, "the grid isn't in virtual mode")
        let built = try lazyStack(in: root).builtIndices
        XCTAssertEqual(built.first, 0)
        XCTAssertGreaterThan(built.count, 15)
        XCTAssertLessThan(built.count, 180, "built \(built.count) of 3000 cells")
        XCTAssertEqual(built.count % 3, 0, "a line is built in part")
        XCTAssertEqual(built, Array(0..<built.count))
        XCTAssertEqual(probe.checkPaired(), Set(built))
    }

    /// Cells sit in their columns' tracks, a line at a time.
    func testCellsAreInTheirColumns() throws {
        let columns = [GridItem(alignment: .leading), GridItem(alignment: .leading), GridItem(alignment: .leading)]
        let root = try show(GridScrollFeed(probe: Probe(), columns: columns, count: 30))
        let grid = try lazyStack(in: root).hwnd
        var client = RECT()
        GetClientRect(grid, &client)
        let expected = win32GridTracks(columns, available: client.right, px: { px($0, for: grid) }).map(\.offset)
        for id in 0..<6 {
            XCTAssertEqual(try textLeft("counter \(id): 0", in: root, relativeTo: grid), expected[id % 3], "cell \(id)")
        }
        XCTAssertEqual(try textTop("counter 0: 0", in: root), try textTop("counter 2: 0", in: root))
        XCTAssertEqual(try textTop("counter 3: 0", in: root) - textTop("counter 0: 0", in: root),
                       try textTop("counter 6: 0", in: root) - textTop("counter 3: 0", in: root))
        XCTAssertGreaterThan(try textTop("counter 3: 0", in: root), try textTop("counter 0: 0", in: root))
    }

    /// Scrolling to the end and back is balanced, the last cell is built,
    /// and a cell keeps its state by its element's id.
    func testScrollingIsBalancedAndKeepsCellState() throws {
        let probe = Probe()
        let root = try show(GridScrollFeed(probe: probe))
        let scroll = try scrollView(in: root)
        try XCTUnwrap(probe.counters[4]).wrappedValue = 9
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 4: 9"))

        send(scroll, SB_BOTTOM)
        pump()
        send(scroll, SB_BOTTOM)
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 2999: 0"), "the last cell isn't built")
        XCTAssertFalse(texts(in: root).contains("counter 4: 9"), "cell 4 wasn't destroyed")
        XCTAssertEqual(probe.disappeared(4), 1)

        pageToTop(scroll)
        XCTAssertTrue(texts(in: root).contains("counter 4: 9"), "cell 4 lost its state")
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices))
    }

    /// An adaptive grid fits its columns to the width: narrowed, it has
    /// fewer columns, and the cells move to new lines.
    func testAdaptiveColumnsFollowTheWidth() throws {
        let root = try show(GridScrollFeed(probe: Probe(), columns: [GridItem(.adaptive(minimum: 90))], count: 200))
        XCTAssertEqual(try textTop("counter 0: 0", in: root), try textTop("counter 1: 0", in: root),
                       "the wide grid has one column")
        SetWindowPos(root, nil, 0, 0, 120, 300, UINT(SWP_NOZORDER | SWP_NOMOVE))
        pump()
        XCTAssertGreaterThan(try textTop("counter 1: 0", in: root), try textTop("counter 0: 0", in: root),
                             "the narrow grid still has several columns")
        let built = try lazyStack(in: root).builtIndices
        XCTAssertLessThan(built.count, 60)
    }

    /// A LazyVGrid not in a ScrollView builds every cell, as before.
    func testGridOutsideScrollViewIsEager() throws {
        let root = try show(LazyVGrid(columns: [GridItem(), GridItem()]) {
            ForEach((0..<40).map(Item.init)) { Text("e\($0.id)") }
        })
        XCTAssertNotNil(([root] + descendants(of: root)).lazy.compactMap(winLazyGridState(of:)).first)
        XCTAssertEqual(texts(in: root).filter { $0.hasPrefix("e") }.count, 40)
    }
}

// MARK: - ScrollViewReader into unbuilt rows (#287 phase 3)

/// A row whose height varies with its id, so estimated offsets are wrong
/// until rows are measured.
private struct TallRow: View {
    let probe: Probe
    let id: Int
    var body: some View {
        Text("row \(id)")
            .padding(.vertical, (id % 4) * 6)
            .onAppear { probe.events.append(.appear(id)) }
            .onDisappear { probe.events.append(.disappear(id)) }
    }
}

/// A reader around a lazy stack (or grid) of `count` rows; with a header,
/// the scroll view isn't in virtual mode.
private struct ReaderFeed: View {
    let probe: Probe
    var count = 1000
    var header = false
    var grid = false
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            // Each its own ScrollView: a lazy stack or grid that is the
            // whole content runs in virtual mode.
            if header {
                ScrollView {
                    VStack {
                        Text("header")
                        LazyVStack {
                            ForEach((0..<count).map(Item.init)) { TallRow(probe: probe, id: $0.id) }
                        }
                    }
                }
            } else if grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(), GridItem(), GridItem()]) {
                        ForEach((0..<count).map(Item.init)) { TallRow(probe: probe, id: $0.id) }
                    }
                }
            } else {
                ScrollView {
                    LazyVStack {
                        ForEach((0..<count).map(Item.init)) { TallRow(probe: probe, id: $0.id) }
                    }
                }
            }
        }
    }
}

final class Win32LazyScrollToTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The top of row `id`'s text in the scroll view's client area.
    private func rowTop(_ id: Int, in root: HWND) throws -> Int32 {
        let scroll = try scrollView(in: root)
        var r = RECT()
        GetWindowRect(try textWindow("row \(id)", in: root), &r)
        var pt = POINT(x: r.left, y: r.top)
        ScreenToClient(scroll, &pt)
        return pt.y
    }

    private func scroll(_ probe: Probe, to id: Int, anchor: UnitPoint? = .top) throws {
        try XCTUnwrap(probe.proxy).scrollTo(id, anchor: anchor)
        pump()
    }

    /// Scrolling to a row far below, never built, with `.top`, builds it and
    /// puts it at the top, though the rows above have other heights than the
    /// estimate. (Target rows have no padding: their text is at the row's
    /// top.) Without an anchor, a row far below comes to the bottom (#704).
    func testScrollToUnbuiltRow() throws {
        let probe = Probe()
        let root = try show(ReaderFeed(probe: probe))
        XCTAssertEqual(winScrollViewState(of: try scrollView(in: root))?.isVirtual, true)
        XCTAssertEqual(probe.appeared(700), 0)
        try scroll(probe, to: 700)
        XCTAssertEqual(probe.appeared(700), 1)
        let top = try rowTop(700, in: root)
        XCTAssertGreaterThanOrEqual(top, -2)
        XCTAssertLessThanOrEqual(top, 2, "row 700 isn't at the top (at \(top))")
        XCTAssertFalse(try lazyStack(in: root).builtIndices.contains(0))
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices))

        // And back up.
        try scroll(probe, to: 4)
        XCTAssertLessThanOrEqual(abs(try rowTop(4, in: root)), 2)
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices))

        // Without an anchor: to the bottom of the visible area.
        try scroll(probe, to: 600, anchor: nil)
        XCTAssertEqual(probe.appeared(600), 1)
        // (Row 600 has no padding: its text's bottom is the row's.)
        let scrollWindow = try scrollView(in: root)
        var client = RECT()
        GetClientRect(scrollWindow, &client)
        var r = RECT()
        GetWindowRect(try textWindow("row 600", in: root), &r)
        var bottom = POINT(x: r.left, y: r.bottom)
        ScreenToClient(scrollWindow, &bottom)
        XCTAssertLessThanOrEqual(abs(bottom.y - client.bottom), 2, "row 600 isn't at the bottom (ends at \(bottom.y))")
    }

    /// The last row: the scroll stops at the end, with the row in view.
    func testScrollToLastRow() throws {
        let probe = Probe()
        let root = try show(ReaderFeed(probe: probe))
        try scroll(probe, to: 999)
        let scroll = try scrollView(in: root)
        var client = RECT()
        GetClientRect(scroll, &client)
        let top = try rowTop(999, in: root)
        XCTAssertGreaterThanOrEqual(top, 0)
        XCTAssertLessThan(top, client.bottom, "the last row isn't in view")
    }

    /// Not in virtual mode (a header above the stack), scrolling to an
    /// unbuilt row works too.
    func testScrollToUnbuiltRowWithHeader() throws {
        let probe = Probe()
        let root = try show(ReaderFeed(probe: probe, count: 400, header: true))
        XCTAssertEqual(winScrollViewState(of: try scrollView(in: root))?.isVirtual, false)
        try scroll(probe, to: 300)
        XCTAssertEqual(probe.appeared(300), 1)
        let top = try rowTop(300, in: root)
        XCTAssertGreaterThanOrEqual(top, -2)
        XCTAssertLessThanOrEqual(top, 2, "row 300 isn't at the top (at \(top))")
    }

    /// In a lazy grid, scrolling to a cell brings its line to the top.
    func testScrollToUnbuiltGridCell() throws {
        let probe = Probe()
        let root = try show(ReaderFeed(probe: probe, count: 3000, grid: true))
        XCTAssertEqual(winScrollViewState(of: try scrollView(in: root))?.isVirtual, true)
        try scroll(probe, to: 2000)
        XCTAssertEqual(probe.appeared(2000), 1)
        // Its line (1998-2000) is as tall as cell 1999, whose text is 18 pt
        // below the line's top; the shorter cells are centered in it.
        let lineTop = try rowTop(1999, in: root) - px(18, for: root)
        XCTAssertLessThanOrEqual(abs(lineTop), 2, "cell 2000's line isn't at the top (at \(lineTop))")
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices))
    }
}

// MARK: - Row height changes after it's built

/// A row that grows a second line when its state says so.
private struct GrowingRow: View {
    let probe: Probe
    let id: Int
    @State var expanded = false
    var body: some View {
        let _ = { probe.expanders[id] = $expanded }()
        VStack(spacing: 0) {
            Text("row \(id)")
            if expanded { Text("more \(id)") }
        }
    }
}

private struct GrowingFeed: View {
    let probe: Probe
    var grid = false
    var body: some View {
        if grid {
            ScrollView {
                LazyVGrid(columns: [GridItem(), GridItem()]) {
                    ForEach((0..<500).map(Item.init)) { GrowingRow(probe: probe, id: $0.id) }
                }
            }
        } else {
            ScrollView {
                LazyVStack {
                    ForEach((0..<500).map(Item.init)) { GrowingRow(probe: probe, id: $0.id) }
                }
            }
        }
    }
}

final class Win32LazyRowHeightTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// A built row that grows pushes the rows below it down, and shrinking
    /// brings them back: the cached offsets follow its new height.
    func testGrowingRowMovesTheRowsBelow() throws {
        let probe = Probe()
        let root = try show(GrowingFeed(probe: probe))
        let before = try textTop("row 1", in: root)
        try XCTUnwrap(probe.expanders[0]).wrappedValue = true
        pump()
        XCTAssertTrue(texts(in: root).contains("more 0"))
        let grown = try textTop("row 1", in: root)
        XCTAssertGreaterThan(grown, before, "row 1 didn't move down")
        XCTAssertGreaterThanOrEqual(grown, try textTop("more 0", in: root) + 1, "row 1 overlaps row 0")
        try XCTUnwrap(probe.expanders[0]).wrappedValue = false
        pump()
        XCTAssertEqual(try textTop("row 1", in: root), before, "row 1 didn't move back")
    }

    /// In a grid, a cell that grows makes its line taller and moves the
    /// next line down.
    func testGrowingCellMovesTheNextLine() throws {
        let probe = Probe()
        let root = try show(GrowingFeed(probe: probe, grid: true))
        let before = try textTop("row 2", in: root)
        try XCTUnwrap(probe.expanders[1]).wrappedValue = true
        pump()
        XCTAssertGreaterThan(try textTop("row 2", in: root), before, "the next line didn't move down")
    }
}

// MARK: - Keeping rows across parent rebuilds (#287 phase 3b)

/// Rows of plain text that read a value only the rows read, beside a
/// label of the parent's own.
private struct SuffixFeed: View {
    let probe: Probe
    var list = false
    @State var tick = 0
    @State var suffix = "a"
    var body: some View {
        let _ = { probe.tick = $tick; probe.suffix = $suffix }()
        VStack {
            Text("tick \(tick)")
            if list {
                List {
                    ForEach((0..<300).map(Item.init)) { Text("row \($0.id) \(suffix)") }
                }
            } else {
                ScrollView {
                    LazyVStack {
                        ForEach((0..<300).map(Item.init)) { Text("row \($0.id) \(suffix)") }
                    }
                }
            }
        }
    }
}

final class Win32LazyKeepRowsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The windows of the built rows whose text starts with `prefix`.
    private func rowWindows(_ prefix: String, in root: HWND) -> Set<HWND> {
        Set(descendants(of: root).filter { className(of: $0) == "Static" && windowText(of: $0).hasPrefix(prefix) })
    }

    /// A label beside the list changes: the parent rebuilds, but the list
    /// keeps its window and every built row keeps its windows, and no row
    /// appears or disappears.
    func testLabelChangeKeepsRows() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe, stateful: true))
        let stack = try lazyStack(in: root).hwnd
        let before = rowWindows("counter", in: root)
        XCTAssertGreaterThan(before.count, 5)
        let events = probe.events.count
        probe.tick.wrappedValue += 1
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"), "the parent didn't rebuild")
        XCTAssertEqual(try lazyStack(in: root).hwnd, stack, "the stack window was recreated")
        XCTAssertEqual(rowWindows("counter", in: root), before, "rows were rebuilt")
        XCTAssertEqual(probe.events.count, events, "rows appeared or disappeared")
    }

    /// Plain rows that describe the same are kept too; when what they show
    /// changes, they're rebuilt and show it. Their state reads stay tracked
    /// across a rebuild that kept them.
    func testRowsReadingParentStateUpdate() throws {
        let probe = Probe()
        let root = try show(SuffixFeed(probe: probe))
        let before = rowWindows("row", in: root)
        probe.tick.wrappedValue += 1
        pump()
        XCTAssertEqual(rowWindows("row", in: root), before, "plain rows weren't kept")
        // Read only by the rows, which the last rebuild didn't render again.
        probe.suffix.wrappedValue = "b"
        pump()
        XCTAssertTrue(texts(in: root).contains("row 0 b"), "rows didn't update")
        XCTAssertFalse(texts(in: root).contains { $0.hasSuffix(" a") && $0.hasPrefix("row ") }, "a row kept the old value")
    }

    /// Appending items keeps the built rows' windows; removing the first
    /// row moves the rows below up into its place.
    func testDataChangesKeepTheOtherRows() throws {
        let probe = Probe()
        let root = try show(Feed(probe: probe, count: 100, stateful: true))
        let before = rowWindows("counter", in: root)
        probe.items.wrappedValue = (0..<120).map(Item.init)
        pump()
        XCTAssertEqual(rowWindows("counter", in: root), before, "appending rebuilt the visible rows")

        let top0 = try textTop("counter 0: 0", in: root)
        let row1 = try textWindow("counter 1: 0", in: root)
        probe.items.wrappedValue = (1..<120).map(Item.init)
        pump()
        XCTAssertEqual(probe.disappeared(0), 1)
        XCTAssertEqual(try textWindow("counter 1: 0", in: root), row1, "row 1 was rebuilt")
        XCTAssertEqual(try textTop("counter 1: 0", in: root), top0, "row 1 didn't move up")
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices.map { $0 + 1 }))
    }

    /// A List keeps its rows the same way.
    func testListKeepsRows() throws {
        let probe = Probe()
        let root = try show(SuffixFeed(probe: probe, list: true))
        let before = rowWindows("row", in: root)
        XCTAssertGreaterThan(before.count, 5)
        probe.tick.wrappedValue += 1
        pump()
        XCTAssertEqual(rowWindows("row", in: root), before)
        probe.suffix.wrappedValue = "c"
        pump()
        XCTAssertTrue(texts(in: root).contains("row 0 c"))
    }
}

// MARK: - Focus in kept rows (#287 phase 3b, step 3)

/// A row with its own text, so it's kept across parent rebuilds.
private struct EditRow: View {
    let id: Int
    @State var text = ""
    var body: some View {
        TextField("field \(id)", text: $text)
    }
}

private struct EditFeed: View {
    let probe: Probe
    @State var tick = 0
    @State var items = (0..<200).map(Item.init)
    var body: some View {
        let _ = { probe.tick = $tick; probe.items = $items }()
        VStack {
            Text("tick \(tick)")
            ScrollView {
                LazyVStack {
                    ForEach(items) { EditRow(id: $0.id) }
                }
            }
        }
    }
}

final class Win32LazyKeepFocusTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func edits(in root: HWND) -> [HWND] {
        descendants(of: root).filter { className(of: $0) == "Edit" }
    }

    /// A focused field in a kept row keeps its window, the focus and its
    /// selection through a parent rebuild.
    func testFocusedFieldInKeptRowKeepsFocus() throws {
        let probe = Probe()
        let root = try show(EditFeed(probe: probe))
        SetFocus(edits(in: root)[3])
        "hello".withCString(encodedAs: UTF16.self) { SetWindowTextW(edits(in: root)[3], $0) }
        pump()
        // Typing rebuilt the row's own host: the field is a new window.
        let field = edits(in: root)[3]
        XCTAssertEqual(GetFocus(), field)
        SendMessageW(field, UINT(EM_SETSEL), 1, 3)

        probe.tick.wrappedValue += 1
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"))
        XCTAssertTrue(IsWindow(field), "the field's window was recreated")
        XCTAssertEqual(GetFocus(), field, "focus moved")
        var start: DWORD = 0, end: DWORD = 0
        SendMessageW(field, UINT(EM_GETSEL), WPARAM(UInt(bitPattern: Int(bitPattern: withUnsafeMutablePointer(to: &start) { $0 })))
                     , LPARAM(Int(bitPattern: withUnsafeMutablePointer(to: &end) { $0 })))
        XCTAssertEqual([start, end], [1, 3], "the selection changed")
    }

    /// A row inserted above the focused one: the focus and the text stay
    /// with the kept field, not with the control now at its old position.
    func testInsertAboveKeepsFocusAndText() throws {
        let probe = Probe()
        let root = try show(EditFeed(probe: probe))
        SetFocus(edits(in: root)[3])
        "hello".withCString(encodedAs: UTF16.self) { SetWindowTextW(edits(in: root)[3], $0) }
        pump()
        let field = edits(in: root)[3]
        XCTAssertEqual(GetFocus(), field)

        probe.items.wrappedValue.insert(Item(id: -1), at: 0)
        pump()
        let now = edits(in: root)
        XCTAssertTrue(IsWindow(field), "the field's window was recreated")
        XCTAssertEqual(GetFocus(), field, "focus moved to \(now.firstIndex(of: GetFocus()!) ?? -1)")
        XCTAssertEqual(now.firstIndex(of: field), 4)
        XCTAssertEqual(now.map { windowText(of: $0) }.filter { $0 == "hello" }.count, 1, "the text was copied: \(now.map { windowText(of: $0) })")
        XCTAssertEqual(windowText(of: field), "hello")
    }

    /// A composition in a row's field holds a parent rebuild back (#249);
    /// once it ends, the rebuild runs and keeps the field: its window and
    /// the focus.
    func testCompositionInKeptRowThenParentRebuild() throws {
        let probe = Probe()
        let root = try show(EditFeed(probe: probe))
        SetFocus(edits(in: root)[2])
        let field = edits(in: root)[2]
        XCTAssertEqual(GetFocus(), field)
        SendMessageW(field, UINT(WM_IME_STARTCOMPOSITION), 0, 0)

        probe.tick.wrappedValue += 1
        pump()
        XCTAssertFalse(texts(in: root).contains("tick 1"), "the rebuild didn't wait for the composition")
        XCTAssertTrue(winIsComposing(field), "the composition ended")

        SendMessageW(field, UINT(WM_IME_ENDCOMPOSITION), 0, 0)
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"), "the parent didn't rebuild after the composition")
        XCTAssertTrue(IsWindow(field), "the field was recreated")
        XCTAssertEqual(GetFocus(), field)
    }
}

// MARK: - Inserting above the visible rows (#287 phase 3b, step 4)

private enum ItemsFeedKind { case stack, grid, list }

/// 200 rows of plain text, the items in the parent's state.
private struct ItemsFeed: View {
    let probe: Probe
    let kind: ItemsFeedKind
    @State var items = (0..<200).map(Item.init)
    var body: some View {
        let _ = { probe.items = $items }()
        switch kind {
        case .stack:
            ScrollView {
                LazyVStack { ForEach(items) { Text("row \($0.id)") } }
            }
        case .grid:
            ScrollView {
                LazyVGrid(columns: [GridItem(), GridItem(), GridItem()]) { ForEach(items) { Text("row \($0.id)") } }
            }
        case .list:
            List { ForEach(items) { Text("row \($0.id)") } }
        }
    }
}

/// The lazy stack in a stateful child's body: the child's host rebuilds,
/// the ScrollView around it stays.
private struct ChildItemsStack: View {
    let probe: Probe
    @State var items = (0..<200).map(Item.init)
    var body: some View {
        let _ = { probe.items = $items }()
        LazyVStack { ForEach(items) { Text("row \($0.id)") } }
    }
}

final class Win32LazyInsertAboveTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// Scroll a few pages down; returns the first row fully in view, and
    /// the distance between consecutive rows (lines).
    private func scrollDown(_ root: HWND, perLine: Int = 1) throws -> (id: Int, pitch: Int32) {
        let scroll = try scrollView(in: root)
        for _ in 0..<3 { send(scroll, SB_PAGEDOWN) }
        pump()
        var client = RECT()
        GetClientRect(scroll, &client)
        var origin = POINT(x: 0, y: 0)
        ClientToScreen(scroll, &origin)
        let visible = descendants(of: root).filter { className(of: $0) == "Static" && windowText(of: $0).hasPrefix("row ") }
            .compactMap { hwnd -> (Int, Int32)? in
                var r = RECT()
                GetWindowRect(hwnd, &r)
                guard r.top >= origin.y, r.bottom <= origin.y + client.bottom,
                      let id = Int(windowText(of: hwnd).dropFirst(4)) else { return nil }
                return (id, r.top)
            }
            .sorted { $0.1 < $1.1 }
        let first = try XCTUnwrap(visible.first, "no row in view")
        XCTAssertGreaterThan(first.0, 20, "didn't scroll down")
        let pitch = try textTop("row \(first.0 + perLine)", in: root) - first.1
        return (first.0, pitch)
    }

    /// A LazyVStack keeps its visible rows where they are when items are
    /// inserted or removed above them, as SwiftUI's does.
    func testLazyVStackKeepsVisibleRowsInPlace() throws {
        let probe = Probe()
        let root = try show(ItemsFeed(probe: probe, kind: .stack))
        let (id, _) = try scrollDown(root)
        let top = try textTop("row \(id)", in: root)

        probe.items.wrappedValue.insert(contentsOf: (1...10).map { Item(id: -$0) }, at: 0)
        pump()
        XCTAssertEqual(try textTop("row \(id)", in: root), top, "inserting above moved the visible rows")

        probe.items.wrappedValue.removeFirst(5)
        pump()
        XCTAssertEqual(try textTop("row \(id)", in: root), top, "removing above moved the visible rows")

        // Below: nothing moves either.
        probe.items.wrappedValue.insert(Item(id: 1000), at: probe.items.wrappedValue.count - 1)
        pump()
        XCTAssertEqual(try textTop("row \(id)", in: root), top)
    }

    /// When the scroll view stays (the stack is in a child's body, whose
    /// host rebuilds), the rows are kept in place too.
    func testKeptInPlaceWhenTheScrollViewStays() throws {
        let probe = Probe()
        let root = try show(ScrollView { ChildItemsStack(probe: probe) })
        let scroll = try scrollView(in: root)
        let (id, _) = try scrollDown(root)
        let top = try textTop("row \(id)", in: root)
        probe.items.wrappedValue.insert(contentsOf: (1...10).map { Item(id: -$0) }, at: 0)
        pump()
        XCTAssertEqual(try scrollView(in: root), scroll, "the scroll view was recreated")
        XCTAssertEqual(try textTop("row \(id)", in: root), top, "inserting above moved the visible rows")
    }

    /// A LazyVGrid keeps its visible lines in place the same way.
    func testLazyVGridKeepsVisibleLinesInPlace() throws {
        let probe = Probe()
        let root = try show(ItemsFeed(probe: probe, kind: .grid))
        let (id, _) = try scrollDown(root, perLine: 3)
        let top = try textTop("row \(id)", in: root)
        probe.items.wrappedValue.insert(contentsOf: (1...6).map { Item(id: -$0) }, at: 0)
        pump()
        XCTAssertEqual(try textTop("row \(id)", in: root), top, "inserting above moved the visible lines")
    }

    /// A List keeps its scroll offset instead, as SwiftUI's does: the
    /// visible rows move down by the rows inserted above them.
    func testListKeepsItsOffset() throws {
        let probe = Probe()
        let root = try show(ItemsFeed(probe: probe, kind: .list))
        let (id, pitch) = try scrollDown(root)
        let top = try textTop("row \(id)", in: root)
        probe.items.wrappedValue.insert(contentsOf: (1...2).map { Item(id: -$0) }, at: 0)
        pump()
        XCTAssertEqual(try textTop("row \(id)", in: root), top + 2 * pitch, "the List's rows didn't move with its offset")
    }
}
