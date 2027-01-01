import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #292: Windows keeps a child window's position within 16 bits of its
// parent's origin. Non-virtual ScrollView content taller than 32,767 px
// scrolls in tall mode, so every row shows where layout put it, also past the
// 65,535 px Windows allows a window's height (#436).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITallScrollTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, tallScrollTestProc, 96, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let tallScrollTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(timeoutMs: DWORD = 50) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < timeoutMs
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 128)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func scroller(in root: HWND) throws -> HWND {
    if className(of: root) == "SwiftUIScrollView" { return root }
    return try XCTUnwrap(descendants(of: root).first { className(of: $0) == "SwiftUIScrollView" }, "no scroll view")
}

/// The windows showing "row k", by k.
private func rows(in scroller: HWND) -> [Int: HWND] {
    var result: [Int: HWND] = [:]
    for hwnd in descendants(of: scroller) {
        let text = windowText(of: hwnd)
        guard text.hasPrefix("row "), let k = Int(text.dropFirst(4)) else { continue }
        result[k] = hwnd
    }
    return result
}

/// `hwnd`'s top and bottom on screen, in `scroller`'s client area.
private func shownSpan(_ hwnd: HWND, in scroller: HWND) -> (top: Int32, bottom: Int32) {
    var rect = RECT()
    WinSDK.GetWindowRect(hwnd, &rect)
    var pt = POINT(x: rect.left, y: rect.top)
    ScreenToClient(scroller, &pt)
    return (pt.y, pt.y + rect.bottom - rect.top)
}

private func viewHeight(_ scroller: HWND) -> Int32 {
    var rect = RECT()
    WinSDK.GetClientRect(scroller, &rect)
    return rect.bottom - rect.top
}

/// Whether `hwnd`'s center shows: inside every window above it up to the
/// scroll view's client area, and inside each one's window region.
private func isShown(_ hwnd: HWND, in scroller: HWND) -> Bool {
    var rect = RECT()
    WinSDK.GetWindowRect(hwnd, &rect)
    let center = POINT(x: (rect.left + rect.right) / 2, y: (rect.top + rect.bottom) / 2)
    var window = GetParent(hwnd)
    while let w = window {
        var bounds = RECT()
        if w == scroller {
            WinSDK.GetClientRect(w, &bounds)
            var origin = POINT(x: 0, y: 0)
            ClientToScreen(w, &origin)
            OffsetRect(&bounds, origin.x, origin.y)
            return PtInRect(&bounds, center)
        }
        WinSDK.GetWindowRect(w, &bounds)
        guard PtInRect(&bounds, center) else { return false }
        let region = CreateRectRgn(0, 0, 0, 0)
        defer { DeleteObject(region) }
        if GetWindowRgn(w, region) != ERROR,
           !PtInRegion(region, center.x - bounds.left, center.y - bounds.top) {
            return false
        }
        window = GetParent(w)
    }
    return false
}

private func makeTall(rows count: Int = 2000) throws -> (HWND, ScrollViewState) {
    let view = ScrollView { VStack { ForEach(0..<count, id: \.self) { Text("row \($0)") } } }
    let root = try XCTUnwrap(winRenderView(view, in: testContext()))
    let s = try scroller(in: root)
    SetWindowPos(s, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
    return (s, try XCTUnwrap(winScrollViewState(of: s)))
}

/// Rows 0 and 1, measured at the top: rows are one height apart by the
/// same spacing, so row k's content y is `first + k * pitch`.
private func rowGeometry(_ s: HWND) throws -> (first: Int32, pitch: Int32, height: Int32) {
    let all = rows(in: s)
    let a = shownSpan(try XCTUnwrap(all[0]), in: s)
    let b = shownSpan(try XCTUnwrap(all[1]), in: s)
    return (a.top, b.top - a.top, a.bottom - a.top)
}

/// Every row that should show at the current offset shows, where layout
/// put it.
private func assertVisibleRowsInPlace(_ s: HWND, _ state: ScrollViewState, count: Int,
                                      geometry g: (first: Int32, pitch: Int32, height: Int32),
                                      file: StaticString = #filePath, line: UInt = #line) {
    let all = rows(in: s)
    let viewH = viewHeight(s)
    var checked = 0
    for k in 0..<count {
        let expected = g.first + Int32(k) * g.pitch - state.scrollY
        guard expected >= 0, expected + g.height <= viewH else { continue }
        guard let row = all[k] else { XCTFail("no row \(k)", file: file, line: line); return }
        XCTAssertEqual(shownSpan(row, in: s).top, expected, "row \(k) misplaced at \(state.scrollY)",
                       file: file, line: line)
        XCTAssertTrue(isShown(row, in: s), "row \(k) hidden at \(state.scrollY)", file: file, line: line)
        checked += 1
    }
    XCTAssertGreaterThan(checked, 5, "too few rows in view", file: file, line: line)
}

private final class Probe {
    var proxy: ScrollViewProxy?
    var tick: Binding<Int>?
}

private struct ReaderRows: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView {
                VStack { ForEach(0..<2000, id: \.self) { Text("row \($0)").id($0) } }
            }
        }
    }
}

private struct FieldRow: View {
    let k: Int
    @Binding var text: String
    var body: some View {
        if k == 1800 { TextField("field", text: $text) } else { Text("row \(k)") }
    }
}

private struct FieldInTallContent: View {
    let probe: Probe
    @State var tick = 0
    @State var text = "far"
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            Text("tick \(tick)")
            ScrollView {
                VStack { ForEach(0..<2000, id: \.self) { FieldRow(k: $0, text: $text) } }
            }
        }
    }
}

final class Win32TallScrollContentTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// The issue's repro: at the end, the last row shows at the bottom.
    func testEndOfTallContentShowsLastRow() throws {
        let (s, state) = try makeTall()
        XCTAssertGreaterThan(state.contentHeight, 32767, "content not tall enough")
        let g = try rowGeometry(s)
        winScrollViewScroll(s, state: state, to: .max)
        XCTAssertEqual(state.scrollY, state.contentHeight - viewHeight(s))
        let last = try XCTUnwrap(rows(in: s)[1999])
        let span = shownSpan(last, in: s)
        XCTAssertLessThanOrEqual(span.bottom, viewHeight(s))
        XCTAssertGreaterThan(span.top, viewHeight(s) - 3 * g.pitch, "last row isn't at the end")
        XCTAssertTrue(isShown(last, in: s))
        assertVisibleRowsInPlace(s, state, count: 2000, geometry: g)
    }

    /// In the middle, around 40,000 px, rows show where layout put them.
    func testMiddleOfTallContentShowsRows() throws {
        let (s, state) = try makeTall(rows: 3000)
        let g = try rowGeometry(s)
        winScrollViewScroll(s, state: state, to: 40_000)
        XCTAssertEqual(state.scrollY, 40_000)
        assertVisibleRowsInPlace(s, state, count: 3000, geometry: g)
    }

    /// Scrolling there by page, as the scroll bar does, and back up: every
    /// stop shows the rows in place.
    func testScrollingThroughTallContentByMessages() throws {
        let (s, state) = try makeTall()
        let g = try rowGeometry(s)
        for _ in 0..<200 { SendMessageW(s, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0) }
        XCTAssertEqual(state.scrollY, state.contentHeight - viewHeight(s))
        assertVisibleRowsInPlace(s, state, count: 2000, geometry: g)
        for step in 0..<200 {
            SendMessageW(s, UINT(WM_VSCROLL), WPARAM(SB_PAGEUP), 0)
            if step % 7 == 0 { assertVisibleRowsInPlace(s, state, count: 2000, geometry: g) }
        }
        XCTAssertEqual(state.scrollY, 0)
        assertVisibleRowsInPlace(s, state, count: 2000, geometry: g)
    }

    /// Content under the limit: every window stays where layout put it, as
    /// before: rows at their offsets in the stack, the content at -offset,
    /// nothing clipped by a window region.
    func testContentUnderTheLimitIsUnchanged() throws {
        let (s, state) = try makeTall(rows: 100)
        XCTAssertLessThan(state.contentHeight, 32767)
        let g = try rowGeometry(s)
        for offset: Int32 in [0, 500, .max] {
            winScrollViewScroll(s, state: state, to: offset)
            let content = try XCTUnwrap(state.child)
            XCTAssertEqual(shownSpan(content, in: s).top, -state.scrollY)
            for (k, row) in rows(in: s) {
                XCTAssertEqual(shownSpan(row, in: s).top, g.first + Int32(k) * g.pitch - state.scrollY)
            }
            let region = CreateRectRgn(0, 0, 0, 0)
            defer { DeleteObject(region) }
            for window in descendants(of: s) {
                XCTAssertEqual(GetWindowRgn(window, region), ERROR, "a window got a region")
            }
        }
    }

    /// `ScrollViewReader.scrollTo` a row past 32,767 px puts it at the top.
    func testScrollToRowPastTheLimit() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(ReaderRows(probe: probe), in: testContext()))
        let s = try scroller(in: root)
        SetWindowPos(s, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
        let state = try XCTUnwrap(winScrollViewState(of: s))
        let g = try rowGeometry(s)
        let target = 1900
        XCTAssertGreaterThan(g.first + Int32(target) * g.pitch, 32767)
        try XCTUnwrap(probe.proxy).scrollTo(target, anchor: .top)
        XCTAssertEqual(state.scrollY, g.first + Int32(target) * g.pitch)
        let row = try XCTUnwrap(rows(in: s)[target])
        XCTAssertEqual(shownSpan(row, in: s).top, 0)
        XCTAssertTrue(isShown(row, in: s))
    }

    /// A focused TextField in a row past the limit keeps the focus across a
    /// rebuild, and shows where layout put it.
    func testFocusedFieldPastTheLimitKeepsFocusAcrossRebuild() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(FieldInTallContent(probe: probe), in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 340, UINT(SWP_NOZORDER))
        pump()
        let s = try scroller(in: root)
        let state = try XCTUnwrap(winScrollViewState(of: s))
        let g = try rowGeometry(s)
        let fieldTop = g.first + 1800 * g.pitch
        XCTAssertGreaterThan(fieldTop, 32767)
        winScrollViewScroll(s, state: state, to: fieldTop - 50)
        let field = try XCTUnwrap(descendants(of: s).first { className(of: $0) == "Edit" })
        XCTAssertTrue(isShown(field, in: s), "field hidden before the rebuild")
        // Its row starts at 50; the Edit sits a few px into it.
        let shownTop = shownSpan(field, in: s).top
        XCTAssertTrue((50..<80).contains(shownTop), "field at \(shownTop)")
        SetFocus(field)
        XCTAssertEqual(GetFocus(), field)

        try XCTUnwrap(probe.tick).wrappedValue = 1
        pump()
        XCTAssertTrue(descendants(of: root).contains { windowText(of: $0) == "tick 1" }, "no rebuild")
        let after = try scroller(in: root)
        let afterState = try XCTUnwrap(winScrollViewState(of: after))
        let newField = try XCTUnwrap(descendants(of: after).first { className(of: $0) == "Edit" })
        XCTAssertEqual(GetFocus(), newField, "focus lost")
        XCTAssertEqual(afterState.scrollY, fieldTop - 50, "offset not kept")
        XCTAssertTrue(isShown(newField, in: after), "field hidden after the rebuild")
        XCTAssertEqual(shownSpan(newField, in: after).top, shownTop)
    }

    /// A tall stack above a footer: at the end the footer shows, and no
    /// sibling's visible area (the stack, shifted down) covers it.
    func testFooterBelowTallStackShows() throws {
        let view = ScrollView {
            VStack {
                VStack { ForEach(0..<2000, id: \.self) { Text("row \($0)") } }
                Text("footer")
            }
        }
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        let s = try scroller(in: root)
        SetWindowPos(s, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
        let state = try XCTUnwrap(winScrollViewState(of: s))
        winScrollViewScroll(s, state: state, to: .max)
        let footer = try XCTUnwrap(descendants(of: s).first { windowText(of: $0) == "footer" })
        let span = shownSpan(footer, in: s)
        XCTAssertLessThanOrEqual(span.bottom, viewHeight(s))
        XCTAssertGreaterThanOrEqual(span.top, 0)
        XCTAssertTrue(isShown(footer, in: s))
        var rect = RECT()
        GetWindowRect(footer, &rect)
        let center = POINT(x: (rect.left + rect.right) / 2, y: (rect.top + rect.bottom) / 2)
        var sibling = GetWindow(GetParent(footer), UINT(GW_CHILD))
        while let w = sibling {
            sibling = GetWindow(w, UINT(GW_HWNDNEXT))
            guard w != footer else { continue }
            var bounds = RECT()
            GetWindowRect(w, &bounds)
            guard PtInRect(&bounds, center) else { continue }
            let region = CreateRectRgn(0, 0, 0, 0)
            defer { DeleteObject(region) }
            XCTAssertNotEqual(GetWindowRgn(w, region), ERROR, "a sibling covers the footer")
            XCTAssertFalse(PtInRegion(region, center.x - bounds.left, center.y - bounds.top),
                           "a sibling's region covers the footer")
        }
        let last = try XCTUnwrap(rows(in: s)[1999])
        XCTAssertTrue(isShown(last, in: s))
        XCTAssertLessThanOrEqual(shownSpan(last, in: s).bottom, span.top)
    }

    /// #436: content taller than the 65,535 px Windows allows a window
    /// keeps its height, and the end shows the last row in place.
    func testContentPastTheWindowCapShowsLastRow() throws {
        let (s, state) = try makeTall(rows: 4000)
        let g = try rowGeometry(s)
        XCTAssertGreaterThan(state.contentHeight, win32MaxWindowExtent, "content not past the cap")
        XCTAssertGreaterThanOrEqual(state.contentHeight, g.first + 3999 * g.pitch + g.height,
                                    "content height cut at the cap")
        winScrollViewScroll(s, state: state, to: .max)
        XCTAssertEqual(state.scrollY, state.contentHeight - viewHeight(s))
        let last = try XCTUnwrap(rows(in: s)[3999])
        let span = shownSpan(last, in: s)
        XCTAssertLessThanOrEqual(span.bottom, viewHeight(s))
        XCTAssertGreaterThan(span.top, viewHeight(s) - 3 * g.pitch, "last row isn't at the end")
        XCTAssertTrue(isShown(last, in: s))
        assertVisibleRowsInPlace(s, state, count: 4000, geometry: g)
    }

    /// #436: on both sides of the cap, rows show where layout put them.
    func testRowsAroundTheWindowCapShowInPlace() throws {
        let (s, state) = try makeTall(rows: 4000)
        let g = try rowGeometry(s)
        for offset: Int32 in [60_000, 65_400, 70_000, 40_000] {
            winScrollViewScroll(s, state: state, to: offset)
            XCTAssertEqual(state.scrollY, offset)
            assertVisibleRowsInPlace(s, state, count: 4000, geometry: g)
        }
    }

    /// #436: paging down to the end of content past the cap and back up.
    func testPagingThroughContentPastTheWindowCap() throws {
        let (s, state) = try makeTall(rows: 4000)
        let g = try rowGeometry(s)
        for _ in 0..<400 { SendMessageW(s, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0) }
        XCTAssertEqual(state.scrollY, state.contentHeight - viewHeight(s))
        assertVisibleRowsInPlace(s, state, count: 4000, geometry: g)
        for step in 0..<400 {
            SendMessageW(s, UINT(WM_VSCROLL), WPARAM(SB_PAGEUP), 0)
            if step % 13 == 0 { assertVisibleRowsInPlace(s, state, count: 4000, geometry: g) }
        }
        XCTAssertEqual(state.scrollY, 0)
    }
}
