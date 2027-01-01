import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// scrollTo(_:anchor:) uses its anchor, and without one moves only as far as
// needed (#704). Expected values measured in SwiftUI on macOS: a view 200
// high, 50 rows of 40 without spacing (offsets 0 to 1800).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIScrollAnchorTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, scrollAnchorTestProc, 704, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let scrollAnchorTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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
        while (GetTickCount() - start) < limitMs, PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            idle = false
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < limitMs && (!idle || (GetTickCount() - start) < timeoutMs)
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

/// Points to pixels.
private func pts(_ points: Int32, _ hwnd: HWND) -> Int32 { px(Double(points), for: hwnd) }

private func scrollViews(in root: HWND) -> [HWND] {
    ([root] + descendants(of: root)).filter { className(of: $0) == "SwiftUIScrollView" }
}

private func show<V: View>(_ view: V) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(VStack(spacing: 0) { view; Spacer() }, in: testContext()))
    SetWindowPos(root, nil, 0, 0, 500, 300, UINT(SWP_NOZORDER))
    pump()
    return root
}

private final class Probe {
    var proxy: ScrollViewProxy?
}

private struct Rows: View {
    let probe: Probe
    let lazy: Bool
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView {
                if lazy {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<50, id: \.self) { i in Text("row \(i)").frame(height: 40) }
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(0..<50, id: \.self) { i in Text("row \(i)").frame(height: 40).id(i) }
                    }
                }
            }
            .frame(height: 200)
        }
    }
}

private struct ListRows: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            List {
                ForEach(0..<50, id: \.self) { i in Text("row \(i)").id(i) }
            }
            .frame(height: 200)
        }
    }
}

/// A row 300 high at 500, among rows of 100.
private struct TallRow: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<5, id: \.self) { i in Text("row \(i)").frame(height: 100) }
                    Text("tall").frame(height: 300).id("tall")
                    ForEach(5..<15, id: \.self) { i in Text("row \(i)").frame(height: 100) }
                }
            }
            .frame(height: 200)
        }
    }
}

/// 50 columns 40 wide in a horizontal scroll view 200 wide.
private struct Columns: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(0..<50, id: \.self) { i in Text("\(i)").frame(width: 40, height: 30).id(i) }
                }
            }
            .frame(width: 200, height: 60)
        }
    }
}

/// Scrolls to row 20 when it appears, in a scroll view 120 high (not the
/// 200 a scroll view has before layout).
private struct ScrollsOnAppear: View {
    let anchor: UnitPoint?
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<50, id: \.self) { i in Text("row \(i)").frame(height: 40).id(i) }
                }
            }
            .frame(height: 120)
            .onAppear { proxy.scrollTo(20, anchor: anchor) }
        }
    }
}

/// A list inside a vertical page.
private struct Nested: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView {
                VStack(spacing: 0) {
                    Text("above").frame(height: 400)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(0..<50, id: \.self) { i in Text("row \(i)").frame(height: 40).id(i) }
                        }
                    }
                    .frame(height: 100)
                    Text("below").frame(height: 400)
                }
            }
            .frame(height: 200)
        }
    }
}

final class Win32ScrollAnchorTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The issue's table: (anchor, from, [row: offset]).
    private let table: [(UnitPoint?, Int32?, [(Int, Int32)])] = [
        (nil, 0, [(2, 0), (20, 640), (26, 880), (49, 1800)]),
        (nil, 1000, [(2, 80), (20, 800), (26, 1000), (49, 1800)]),
        (nil, 1800, [(2, 80), (20, 800), (26, 1040), (49, 1800)]),
        (.top, nil, [(2, 80), (20, 800), (26, 1040), (49, 1800)]),
        (.center, nil, [(2, 0), (20, 720), (26, 960), (49, 1800)]),
        (.bottom, nil, [(2, 0), (20, 640), (26, 880), (49, 1800)]),
        (UnitPoint(x: 0, y: 0.25), nil, [(2, 40), (20, 760), (26, 1000), (49, 1800)]),
    ]

    private func checkTable(lazy: Bool) throws {
        let probe = Probe()
        let root = try show(Rows(probe: probe, lazy: lazy))
        let scroll = try XCTUnwrap(scrollViews(in: root).first)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        let proxy = try XCTUnwrap(probe.proxy)
        for (anchor, from, rows) in table {
            // With an anchor, from anywhere: the rows' start, middle and end.
            for start in from.map({ [$0] }) ?? [0, 1000, 1800] {
                for (row, expected) in rows {
                    winScrollViewScroll(scroll, state: state, to: pts(start, scroll))
                    pump()
                    proxy.scrollTo(row, anchor: anchor)
                    pump()
                    XCTAssertEqual(state.scrollY, pts(expected, scroll),
                                   "\(lazy ? "lazy" : "VStack"): \(String(describing: anchor)) from \(start), row \(row)")
                }
            }
        }
    }

    func testAVStack() throws { try checkTable(lazy: false) }

    func testALazyStack() throws { try checkTable(lazy: true) }

    /// A List: without an anchor a row in view stays, one below comes to the
    /// bottom and one above to the top; .center centers it.
    func testAList() throws {
        let probe = Probe()
        let root = try show(ListRows(probe: probe))
        let scroll = try XCTUnwrap(scrollViews(in: root).first)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        let proxy = try XCTUnwrap(probe.proxy)
        var area = RECT()
        GetClientRect(scroll, &area)
        func rect(_ text: String) throws -> RECT {
            let label = try XCTUnwrap(descendants(of: root).first { className(of: $0) == "Static" && windowText(of: $0) == text }, text)
            var r = RECT()
            GetWindowRect(label, &r)
            var a = POINT(x: r.left, y: r.top), b = POINT(x: r.right, y: r.bottom)
            ScreenToClient(scroll, &a)
            ScreenToClient(scroll, &b)
            return RECT(left: a.x, top: a.y, right: b.x, bottom: b.y)
        }
        proxy.scrollTo(1)
        pump()
        XCTAssertEqual(state.scrollY, 0, "a row in view: no move")
        proxy.scrollTo(20)
        pump()
        let below = try rect("row 20")
        XCTAssertLessThanOrEqual(below.bottom, area.bottom, "row 20 in view")
        XCTAssertGreaterThan(below.bottom, area.bottom - pts(12, scroll), "row 20 at the bottom, not the top")
        proxy.scrollTo(5)
        pump()
        let above = try rect("row 5")
        XCTAssertGreaterThanOrEqual(above.top, 0, "row 5 in view")
        XCTAssertLessThan(above.top, pts(12, scroll), "row 5 at the top")
        proxy.scrollTo(30, anchor: .center)
        pump()
        let centered = try rect("row 30")
        XCTAssertLessThanOrEqual(abs((centered.top + centered.bottom) / 2 - area.bottom / 2), 1, "row 30 centered")
    }

    /// A row higher than the visible area, 300 at 500, without an anchor:
    /// from 0 to its top, from 1000 to its bottom, from 550 it stays. With
    /// an anchor the formula holds.
    func testARowHigherThanTheArea() throws {
        let probe = Probe()
        let root = try show(TallRow(probe: probe))
        let scroll = try XCTUnwrap(scrollViews(in: root).first)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        let proxy = try XCTUnwrap(probe.proxy)
        let cases: [(UnitPoint?, Int32, Int32)] = [
            (nil, 0, 500), (nil, 1000, 600), (nil, 550, 550), (.top, 0, 500), (.center, 0, 550), (.bottom, 0, 600),
        ]
        for (anchor, from, expected) in cases {
            winScrollViewScroll(scroll, state: state, to: pts(from, scroll))
            pump()
            proxy.scrollTo("tall", anchor: anchor)
            pump()
            XCTAssertEqual(state.scrollY, pts(expected, scroll), "\(String(describing: anchor)) from \(from)")
        }
    }

    /// Horizontal: by anchor.x. .top and .bottom have an x of 0.5, so they
    /// center a column; without an anchor, as little as needed.
    func testHorizontal() throws {
        let probe = Probe()
        let root = try show(Columns(probe: probe))
        let scroll = try XCTUnwrap(scrollViews(in: root).first)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        let proxy = try XCTUnwrap(probe.proxy)
        let cases: [(UnitPoint?, Int, Int32)] = [
            (nil, 2, 0), (nil, 20, 640), (.leading, 20, 800), (.top, 20, 720), (.trailing, 20, 640), (.bottom, 2, 0),
        ]
        for (anchor, column, expected) in cases {
            winScrollViewScrollX(scroll, state: state, to: 0)
            pump()
            proxy.scrollTo(column, anchor: anchor)
            pump()
            XCTAssertEqual(state.scrollX, pts(expected, scroll), "\(String(describing: anchor)), column \(column)")
        }
    }

    /// Only the innermost scroll view around the target moves: the page
    /// around the list stays, also if the row is then out of view.
    func testOnlyTheInnermostScrollViewMoves() throws {
        let probe = Probe()
        let root = try show(Nested(probe: probe))
        let views = scrollViews(in: root)
        XCTAssertEqual(views.count, 2)
        let outer = try XCTUnwrap(views.first), inner = try XCTUnwrap(views.last)
        let proxy = try XCTUnwrap(probe.proxy)
        proxy.scrollTo(20, anchor: .top)
        pump()
        XCTAssertEqual(winScrollViewState(of: outer)?.scrollY, 0, "the page stays")
        XCTAssertEqual(winScrollViewState(of: inner)?.scrollY, pts(800, inner), "the list scrolls")
    }

    /// A scrollTo in `.onAppear` goes by the laid-out visible area.
    func testOnAppear() throws {
        for (anchor, expected) in [(nil, 720), (UnitPoint.bottom, 720), (.center, 760), (.top, 800)] as [(UnitPoint?, Int32)] {
            let root = try show(ScrollsOnAppear(anchor: anchor))
            let scroll = try XCTUnwrap(scrollViews(in: root).first)
            var area = RECT()
            GetClientRect(scroll, &area)
            XCTAssertEqual(area.bottom, pts(120, scroll))
            XCTAssertEqual(winScrollViewState(of: scroll)?.scrollY, pts(expected, scroll), "\(String(describing: anchor))")
            DestroyWindow(root)
            pump()
        }
    }

    /// The offset itself.
    func testTheOffset() {
        XCTAssertEqual(win32ScrollOffset(start: 800, length: 40, view: 200, current: 0, anchor: nil), 640)
        XCTAssertEqual(win32ScrollOffset(start: 1040, length: 40, view: 200, current: 1000, anchor: nil), 1000)
        XCTAssertEqual(win32ScrollOffset(start: 80, length: 40, view: 200, current: 1000, anchor: nil), 80)
        XCTAssertEqual(win32ScrollOffset(start: 800, length: 40, view: 200, current: 0, anchor: 0.5), 720)
        XCTAssertEqual(win32ScrollOffset(start: 500, length: 300, view: 200, current: 550, anchor: nil), 550)
        XCTAssertEqual(win32ScrollOffset(start: 500, length: 300, view: 200, current: 1000, anchor: nil), 600)
    }
}
