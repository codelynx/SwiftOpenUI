import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #435: the horizontal counterpart of #292. Non-virtual horizontal ScrollView
// content wider than 32,767 px scrolls in wide mode, so every column shows
// where layout put it. (Past 65,535 px Windows caps a window's width: #436.)

private var testWindow: HWND!
private let testClassName: [WCHAR] = Array("SwiftUIWideScrollTest".utf16) + [0]

private func testContext() -> RenderContext {
    let hInstance = GetModuleHandleW(nil)!
    if testWindow == nil {
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = hInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, hInstance, nil)
        }
        SetWindowSubclass(testWindow, wideScrollTestProc, 93, 0)
    }
    return RenderContext(parent: testWindow, hInstance: hInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let wideScrollTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// A column's label: digits are one width, so every column is too.
private func label(_ k: Int) -> String { "c" + String(format: "%04d", k) }

/// The windows showing column k, by k.
private func columns(in scroller: HWND) -> [Int: HWND] {
    var result: [Int: HWND] = [:]
    for hwnd in descendants(of: scroller) {
        let text = windowText(of: hwnd)
        guard text.count == 5, text.hasPrefix("c"), let k = Int(text.dropFirst()) else { continue }
        result[k] = hwnd
    }
    return result
}

/// `hwnd`'s leading and trailing edge on screen, in `scroller`'s client area.
private func shownSpan(_ hwnd: HWND, in scroller: HWND) -> (left: Int32, right: Int32) {
    var rect = RECT()
    WinSDK.GetWindowRect(hwnd, &rect)
    var pt = POINT(x: rect.left, y: rect.top)
    ScreenToClient(scroller, &pt)
    return (pt.x, pt.x + rect.right - rect.left)
}

private func viewWidth(_ scroller: HWND) -> Int32 {
    var rect = RECT()
    WinSDK.GetClientRect(scroller, &rect)
    return rect.right - rect.left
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

private func makeWide(columns count: Int = 1000) throws -> (HWND, ScrollViewState) {
    let view = ScrollView(.horizontal) { HStack { ForEach(0..<count, id: \.self) { Text(label($0)) } } }
    let root = try XCTUnwrap(winRenderView(view, in: testContext()))
    let s = try scroller(in: root)
    SetWindowPos(s, nil, 0, 0, 400, 120, UINT(SWP_NOZORDER))
    return (s, try XCTUnwrap(winScrollViewState(of: s)))
}

/// Columns 0 and 1, measured at the start: column k's content x is
/// `first + k * pitch`.
private func columnGeometry(_ s: HWND) throws -> (first: Int32, pitch: Int32, width: Int32) {
    let all = columns(in: s)
    let a = shownSpan(try XCTUnwrap(all[0]), in: s)
    let b = shownSpan(try XCTUnwrap(all[1]), in: s)
    return (a.left, b.left - a.left, a.right - a.left)
}

/// Every column that should show at the current offset shows, where layout
/// put it.
private func assertVisibleColumnsInPlace(_ s: HWND, _ state: ScrollViewState, count: Int,
                                         geometry g: (first: Int32, pitch: Int32, width: Int32),
                                         file: StaticString = #filePath, line: UInt = #line) {
    let all = columns(in: s)
    let viewW = viewWidth(s)
    var checked = 0
    for k in 0..<count {
        let expected = g.first + Int32(k) * g.pitch - state.scrollX
        guard expected >= 0, expected + g.width <= viewW else { continue }
        guard let column = all[k] else { XCTFail("no column \(k)", file: file, line: line); return }
        XCTAssertEqual(shownSpan(column, in: s).left, expected, "column \(k) misplaced at \(state.scrollX)",
                       file: file, line: line)
        XCTAssertTrue(isShown(column, in: s), "column \(k) hidden at \(state.scrollX)", file: file, line: line)
        checked += 1
    }
    XCTAssertGreaterThan(checked, 3, "too few columns in view", file: file, line: line)
}

private final class Probe {
    var proxy: ScrollViewProxy?
    var tick: Binding<Int>?
}

private struct ReaderColumns: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView(.horizontal) {
                HStack { ForEach(0..<1000, id: \.self) { Text(label($0)).id($0) } }
            }
        }
    }
}

private struct FieldColumn: View {
    let k: Int
    @Binding var text: String
    var body: some View {
        if k == 900 { TextField("field", text: $text) } else { Text(label(k)) }
    }
}

private struct FieldInWideContent: View {
    let probe: Probe
    @State var tick = 0
    @State var text = "far"
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            Text("tick \(tick)")
            ScrollView(.horizontal) {
                HStack { ForEach(0..<1000, id: \.self) { FieldColumn(k: $0, text: $text) } }
            }
        }
    }
}

final class Win32WideScrollContentTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// The issue's repro: at the end, the last column shows at the trailing edge.
    func testEndOfWideContentShowsLastColumn() throws {
        let (s, state) = try makeWide()
        XCTAssertGreaterThan(state.contentWidth, 32767, "content not wide enough")
        let g = try columnGeometry(s)
        winScrollViewScrollX(s, state: state, to: .max)
        XCTAssertEqual(state.scrollX, state.contentWidth - viewWidth(s))
        let last = try XCTUnwrap(columns(in: s)[999])
        let span = shownSpan(last, in: s)
        XCTAssertLessThanOrEqual(span.right, viewWidth(s))
        XCTAssertGreaterThan(span.left, viewWidth(s) - 3 * g.pitch, "last column isn't at the end")
        XCTAssertTrue(isShown(last, in: s))
        assertVisibleColumnsInPlace(s, state, count: 1000, geometry: g)
    }

    /// #436: content wider than the 65,535 px Windows allows a window keeps
    /// its width, and the end shows the last column in place.
    func testContentPastTheWindowCapShowsLastColumn() throws {
        let (s, state) = try makeWide(columns: 2200)
        let g = try columnGeometry(s)
        XCTAssertGreaterThan(state.contentWidth, win32MaxWindowExtent, "content not past the cap")
        XCTAssertGreaterThanOrEqual(state.contentWidth, g.first + 2199 * g.pitch + g.width,
                                    "content width cut at the cap")
        winScrollViewScrollX(s, state: state, to: .max)
        XCTAssertEqual(state.scrollX, state.contentWidth - viewWidth(s))
        let last = try XCTUnwrap(columns(in: s)[2199])
        let span = shownSpan(last, in: s)
        XCTAssertLessThanOrEqual(span.right, viewWidth(s))
        XCTAssertGreaterThan(span.left, viewWidth(s) - 3 * g.pitch, "last column isn't at the end")
        XCTAssertTrue(isShown(last, in: s))
        assertVisibleColumnsInPlace(s, state, count: 2200, geometry: g)
        for offset: Int32 in [60_000, 65_400, 70_000] {
            winScrollViewScrollX(s, state: state, to: offset)
            XCTAssertEqual(state.scrollX, offset)
            assertVisibleColumnsInPlace(s, state, count: 2200, geometry: g)
        }
    }

    /// In the middle, around 40,000 px, columns show where layout put them.
    func testMiddleOfWideContentShowsColumns() throws {
        let (s, state) = try makeWide()
        let g = try columnGeometry(s)
        winScrollViewScrollX(s, state: state, to: 40_000)
        XCTAssertEqual(state.scrollX, 40_000)
        assertVisibleColumnsInPlace(s, state, count: 1000, geometry: g)
    }

    /// Paging right to the end, as the scroll bar does, and back: every
    /// stop shows the columns in place.
    func testPagingRightAndBack() throws {
        let (s, state) = try makeWide()
        let g = try columnGeometry(s)
        for _ in 0..<200 { SendMessageW(s, UINT(WM_HSCROLL), WPARAM(SB_PAGERIGHT), 0) }
        XCTAssertEqual(state.scrollX, state.contentWidth - viewWidth(s))
        assertVisibleColumnsInPlace(s, state, count: 1000, geometry: g)
        for step in 0..<200 {
            SendMessageW(s, UINT(WM_HSCROLL), WPARAM(SB_PAGELEFT), 0)
            if step % 7 == 0 { assertVisibleColumnsInPlace(s, state, count: 1000, geometry: g) }
        }
        XCTAssertEqual(state.scrollX, 0)
        assertVisibleColumnsInPlace(s, state, count: 1000, geometry: g)
    }

    /// Content under the limit: every window stays where layout put it, as
    /// before, and nothing is clipped by a window region.
    func testContentUnderTheLimitIsUnchanged() throws {
        let (s, state) = try makeWide(columns: 100)
        XCTAssertLessThan(state.contentWidth, 32767)
        let g = try columnGeometry(s)
        for offset: Int32 in [0, 500, .max] {
            winScrollViewScrollX(s, state: state, to: offset)
            let content = try XCTUnwrap(state.child)
            XCTAssertEqual(shownSpan(content, in: s).left, -state.scrollX)
            for (k, column) in columns(in: s) {
                XCTAssertEqual(shownSpan(column, in: s).left, g.first + Int32(k) * g.pitch - state.scrollX)
            }
            let region = CreateRectRgn(0, 0, 0, 0)
            defer { DeleteObject(region) }
            for window in descendants(of: s) {
                XCTAssertEqual(GetWindowRgn(window, region), ERROR, "a window got a region")
            }
        }
    }

    /// `ScrollViewReader.scrollTo` a column past 32,767 px puts it at the
    /// leading edge.
    func testScrollToColumnPastTheLimit() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(ReaderColumns(probe: probe), in: testContext()))
        let s = try scroller(in: root)
        SetWindowPos(s, nil, 0, 0, 400, 120, UINT(SWP_NOZORDER))
        let state = try XCTUnwrap(winScrollViewState(of: s))
        let g = try columnGeometry(s)
        let target = 900
        XCTAssertGreaterThan(g.first + Int32(target) * g.pitch, 32767)
        try XCTUnwrap(probe.proxy).scrollTo(target, anchor: .leading)
        XCTAssertEqual(state.scrollX, g.first + Int32(target) * g.pitch)
        let column = try XCTUnwrap(columns(in: s)[target])
        XCTAssertEqual(shownSpan(column, in: s).left, 0)
        XCTAssertTrue(isShown(column, in: s))
    }

    /// A focused TextField in a column past the limit keeps the focus across
    /// a rebuild, and shows where layout put it.
    func testFocusedFieldPastTheLimitKeepsFocusAcrossRebuild() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(FieldInWideContent(probe: probe), in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 160, UINT(SWP_NOZORDER))
        pump()
        let s = try scroller(in: root)
        let state = try XCTUnwrap(winScrollViewState(of: s))
        let g = try columnGeometry(s)
        let fieldLeft = g.first + 900 * g.pitch
        XCTAssertGreaterThan(fieldLeft, 32767)
        winScrollViewScrollX(s, state: state, to: fieldLeft - 50)
        let field = try XCTUnwrap(descendants(of: s).first { className(of: $0) == "Edit" })
        XCTAssertTrue(isShown(field, in: s), "field hidden before the rebuild")
        let shownLeft = shownSpan(field, in: s).left
        XCTAssertTrue((50..<80).contains(shownLeft), "field at \(shownLeft)")
        SetFocus(field)
        XCTAssertEqual(GetFocus(), field)

        try XCTUnwrap(probe.tick).wrappedValue = 1
        pump()
        XCTAssertTrue(descendants(of: root).contains { windowText(of: $0) == "tick 1" }, "no rebuild")
        let after = try scroller(in: root)
        let afterState = try XCTUnwrap(winScrollViewState(of: after))
        let newField = try XCTUnwrap(descendants(of: after).first { className(of: $0) == "Edit" })
        XCTAssertEqual(GetFocus(), newField, "focus lost")
        XCTAssertEqual(afterState.scrollX, fieldLeft - 50, "offset not kept")
        XCTAssertTrue(isShown(newField, in: after), "field hidden after the rebuild")
        XCTAssertEqual(shownSpan(newField, in: after).left, shownLeft)
    }

    /// A wide HStack before a trailing view: at the end the trailing view
    /// shows, and no sibling's visible area (the stack, shifted right)
    /// covers it.
    func testTrailingViewAfterWideStackShows() throws {
        let view = ScrollView(.horizontal) {
            HStack {
                HStack { ForEach(0..<1000, id: \.self) { Text(label($0)) } }
                Text("trailing")
            }
        }
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        let s = try scroller(in: root)
        SetWindowPos(s, nil, 0, 0, 400, 120, UINT(SWP_NOZORDER))
        let state = try XCTUnwrap(winScrollViewState(of: s))
        winScrollViewScrollX(s, state: state, to: .max)
        let trailing = try XCTUnwrap(descendants(of: s).first { windowText(of: $0) == "trailing" })
        let span = shownSpan(trailing, in: s)
        XCTAssertLessThanOrEqual(span.right, viewWidth(s))
        XCTAssertGreaterThanOrEqual(span.left, 0)
        XCTAssertTrue(isShown(trailing, in: s))
        var rect = RECT()
        GetWindowRect(trailing, &rect)
        let center = POINT(x: (rect.left + rect.right) / 2, y: (rect.top + rect.bottom) / 2)
        var sibling = GetWindow(GetParent(trailing), UINT(GW_CHILD))
        while let w = sibling {
            sibling = GetWindow(w, UINT(GW_HWNDNEXT))
            guard w != trailing else { continue }
            var bounds = RECT()
            GetWindowRect(w, &bounds)
            guard PtInRect(&bounds, center) else { continue }
            let region = CreateRectRgn(0, 0, 0, 0)
            defer { DeleteObject(region) }
            XCTAssertNotEqual(GetWindowRgn(w, region), ERROR, "a sibling covers the trailing view")
            XCTAssertFalse(PtInRegion(region, center.x - bounds.left, center.y - bounds.top),
                           "a sibling's region covers the trailing view")
        }
        let last = try XCTUnwrap(columns(in: s)[999])
        XCTAssertTrue(isShown(last, in: s))
        XCTAssertLessThanOrEqual(shownSpan(last, in: s).right, span.left)
    }
}
