import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #287: a LazyHStack or LazyHGrid in a horizontal ScrollView is virtualized
// as the vertical ones are in a vertical ScrollView. Only the items in the
// viewport plus overscan are built; an item's views appear when it's built
// and disappear when it scrolls out, in pairs; its @State survives
// scrolling and parent rebuilds; a row wider than 32,767 px reaches its
// end; ScrollViewReader reaches items not built yet.

// MARK: - Harness

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILazyHorizontalTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, lazyHorizontalTestProc, 99, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let lazyHorizontalTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func textWindow(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == text }, "no \"\(text)\"")
}

private func scrollView(in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { className(of: $0) == "SwiftUIScrollView" })
}

private func lazyStack(in root: HWND) throws -> Win32LazyStackState {
    try XCTUnwrap(([root] + descendants(of: root)).lazy.compactMap(winLazyStackState(of:)).first,
                  "no virtualized lazy stack")
}

private func send(_ scroll: HWND, _ code: Int32) {
    SendMessageW(scroll, UINT(WM_HSCROLL), WPARAM(code), 0)
}

private func page(_ scroll: HWND, _ code: Int32) {
    var last: Int32 = -1
    var pages = 0
    while pages < 2000 {
        send(scroll, code)
        let pos = GetScrollPos(scroll, INT(SB_HORZ))
        if pos == last { break }
        last = pos
        pages += 1
        if pages % 10 == 0 { pump(timeoutMs: 5) }
    }
    pump()
}

private func show<V: View>(_ view: V) throws -> HWND {
    let root = try XCTUnwrap(winRenderView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
    pump()
    return root
}

/// A window's frame in the scroll view's client coordinates.
private func frame(of hwnd: HWND, in scroll: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    var points = [POINT(x: r.left, y: r.top), POINT(x: r.right, y: r.bottom)]
    ScreenToClient(scroll, &points[0])
    ScreenToClient(scroll, &points[1])
    return RECT(left: points[0].x, top: points[0].y, right: points[1].x, bottom: points[1].y)
}

// MARK: - Probe and views

private enum Event: Equatable {
    case appear(Int)
    case disappear(Int)
}

private final class Probe {
    var events: [Event] = []
    var tick: Binding<Int>!
    var counters: [Int: Binding<Int>] = [:]
    var proxy: ScrollViewProxy?

    func appeared(_ id: Int) -> Int { events.filter { $0 == .appear(id) }.count }
    func disappeared(_ id: Int) -> Int { events.filter { $0 == .disappear(id) }.count }

    func checkPaired(file: StaticString = #filePath, line: UInt = #line) -> Set<Int> {
        var shown: [Int: Bool] = [:]
        for event in events {
            switch event {
            case .appear(let id):
                XCTAssertNotEqual(shown[id], true, "item \(id) appeared twice in a row", file: file, line: line)
                shown[id] = true
            case .disappear(let id):
                XCTAssertEqual(shown[id], true, "item \(id) disappeared without appearing", file: file, line: line)
                shown[id] = false
            }
        }
        return Set(shown.filter(\.value).keys)
    }
}

private struct Item: Identifiable {
    let id: Int
}

private struct Cell: View {
    let probe: Probe
    let id: Int
    var body: some View {
        Text("item \(id)")
            .onAppear { probe.events.append(.appear(id)) }
            .onDisappear { probe.events.append(.disappear(id)) }
    }
}

private struct CounterCell: View {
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

private struct Strip: View {
    let probe: Probe
    var count = 1000
    var stateful = false
    @State var tick = 0
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            Text("tick \(tick)")
            ScrollView(.horizontal) {
                LazyHStack((0..<count).map(Item.init)) { item in
                    if stateful {
                        CounterCell(probe: probe, id: item.id)
                    } else {
                        Cell(probe: probe, id: item.id)
                    }
                }
            }
        }
    }
}

private struct GridStrip: View {
    let probe: Probe
    var body: some View {
        ScrollView(.horizontal) {
            LazyHGrid(rows: [GridItem(.fixed(30)), GridItem(.fixed(30))]) {
                ForEach((0..<600).map(Item.init)) { Cell(probe: probe, id: $0.id) }
            }
        }
    }
}

private struct ReaderStrip: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView(.horizontal) {
                LazyHStack {
                    ForEach((0..<1000).map(Item.init)) { item in
                        // Varying widths, so estimates are off.
                        Cell(probe: probe, id: item.id).frame(width: CGFloat(40 + item.id % 5 * 20))
                    }
                }
            }
        }
    }
}

/// A LazyHStack in a vertical ScrollView: it can't scroll sideways, so
/// it builds every item.
private struct VerticalHost: View {
    let probe: Probe
    var body: some View {
        ScrollView {
            LazyHStack((0..<30).map(Item.init)) { Cell(probe: probe, id: $0.id) }
        }
    }
}

// MARK: - Tests

final class Win32LazyHorizontalTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testOnlyViewportItemsAreBuilt() throws {
        let probe = Probe()
        let root = try show(Strip(probe: probe))
        XCTAssertEqual(winScrollViewState(of: try scrollView(in: root))?.isVirtual, true, "not in virtual mode")
        let built = try lazyStack(in: root).builtIndices
        XCTAssertGreaterThan(built.count, 3)
        XCTAssertLessThan(built.count, 60, "built \(built.count) of 1000 items")
        XCTAssertEqual(built.first, 0)
        XCTAssertEqual(probe.checkPaired(), Set(built))
    }

    /// The items sit side by side, left to right, in the visible area.
    func testItemsAreLaidOutSideways() throws {
        let probe = Probe()
        let root = try show(Strip(probe: probe))
        let scroll = try scrollView(in: root)
        let a = frame(of: try textWindow("item 0", in: root), in: scroll)
        let b = frame(of: try textWindow("item 1", in: root), in: scroll)
        XCTAssertEqual(a.left, 0)
        XCTAssertGreaterThanOrEqual(b.left, a.right, "item 1 isn't to the right of item 0")
        XCTAssertEqual(a.top, b.top, "the items aren't on one line")
    }

    func testScrollToEndAndBackIsBalanced() throws {
        let probe = Probe()
        let root = try show(Strip(probe: probe))
        let scroll = try scrollView(in: root)
        page(scroll, SB_PAGERIGHT)
        let stack = try lazyStack(in: root)
        XCTAssertTrue(stack.builtIndices.contains(999), "the last item isn't built at the end")
        XCTAssertFalse(stack.builtIndices.contains(0))
        XCTAssertEqual(probe.disappeared(0), 1)
        page(scroll, SB_PAGELEFT)
        XCTAssertTrue(stack.builtIndices.contains(0))
        XCTAssertEqual(probe.appeared(0), 2)
        XCTAssertEqual(probe.checkPaired(), Set(stack.builtIndices))
        XCTAssertLessThan(stack.builtIndices.count, 60)
    }

    func testItemStateSurvivesScrollingAndParentRebuild() throws {
        let probe = Probe()
        let root = try show(Strip(probe: probe, stateful: true))
        let scroll = try scrollView(in: root)
        try XCTUnwrap(probe.counters[0]).wrappedValue = 5
        pump()
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"))
        page(scroll, SB_PAGERIGHT)
        XCTAssertFalse(texts(in: root).contains("counter 0: 5"), "item 0 wasn't destroyed")
        page(scroll, SB_PAGELEFT)
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"), "item 0 lost its state scrolling out and back")
        let appearedBefore = probe.events.count
        probe.tick.wrappedValue += 1
        pump()
        XCTAssertTrue(texts(in: root).contains("tick 1"))
        XCTAssertTrue(texts(in: root).contains("counter 0: 5"), "item 0 lost its state in a parent rebuild")
        XCTAssertEqual(probe.events.count, appearedBefore, "a parent rebuild made items appear or disappear")
        _ = probe.checkPaired()
    }

    /// A row far wider than 32,767 px, the farthest Windows places a child
    /// window: at the end the last item is built and in the visible area.
    func testRowWiderThanWindowLimitShowsItsLastItem() throws {
        let probe = Probe()
        let root = try show(Strip(probe: probe, count: 10_000))
        let scroll = try scrollView(in: root)
        send(scroll, SB_RIGHT)
        pump()
        send(scroll, SB_RIGHT)
        pump()
        XCTAssertGreaterThan(GetScrollPos(scroll, INT(SB_HORZ)), 32_767, "the row isn't wider than the window limit")
        XCTAssertTrue(try lazyStack(in: root).builtIndices.contains(9_999), "the last item isn't built")
        var client = RECT()
        GetClientRect(scroll, &client)
        let last = frame(of: try textWindow("item 9999", in: root), in: scroll)
        XCTAssertGreaterThanOrEqual(last.left, 0, "the last item is left of the visible area")
        XCTAssertLessThanOrEqual(last.right, client.right, "the last item is right of the visible area")
        _ = probe.checkPaired()
    }

    /// A LazyHGrid fills each column top to bottom, builds only the
    /// visible columns, and scrolls balanced.
    func testGridBuildsOnlyVisibleColumns() throws {
        let probe = Probe()
        let root = try show(GridStrip(probe: probe))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(winScrollViewState(of: scroll)?.isVirtual, true)
        let built = try lazyStack(in: root).builtIndices
        XCTAssertLessThan(built.count, 120, "built \(built.count) of 600 cells")
        let c0 = frame(of: try textWindow("item 0", in: root), in: scroll)
        let c1 = frame(of: try textWindow("item 1", in: root), in: scroll)
        let c2 = frame(of: try textWindow("item 2", in: root), in: scroll)
        XCTAssertGreaterThan(c1.top, c0.top, "item 1 isn't below item 0")
        XCTAssertGreaterThan(c2.left, c0.left, "item 2 isn't in the next column")
        XCTAssertEqual(c2.top, c0.top)
        page(scroll, SB_PAGERIGHT)
        XCTAssertTrue(try lazyStack(in: root).builtIndices.contains(599))
        page(scroll, SB_PAGELEFT)
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices))
    }

    /// ScrollViewReader reaches an item never built, and puts it at the
    /// leading edge, though the items before it have other widths than the
    /// estimate.
    func testScrollToUnbuiltItem() throws {
        let probe = Probe()
        let root = try show(ReaderStrip(probe: probe))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(probe.appeared(700), 0)
        try XCTUnwrap(probe.proxy).scrollTo(700, anchor: .leading)
        pump()
        XCTAssertEqual(probe.appeared(700), 1)
        // The text is centered in its frame; the frame is the cell's
        // parent window.
        let cell = try XCTUnwrap(GetParent(try textWindow("item 700", in: root)))
        let left = frame(of: cell, in: scroll).left
        XCTAssertLessThanOrEqual(abs(left), 2, "item 700 isn't at the leading edge (at \(left))")
        XCTAssertEqual(probe.checkPaired(), Set(try lazyStack(in: root).builtIndices))
    }

    /// Outside a horizontal ScrollView, a LazyHStack builds every item.
    func testLazyHStackInVerticalScrollViewIsEager() throws {
        let probe = Probe()
        let root = try show(VerticalHost(probe: probe))
        XCTAssertNil(([root] + descendants(of: root)).lazy.compactMap(winLazyStackState(of:)).first)
        XCTAssertEqual(probe.checkPaired(), Set(0..<30))
    }
}
