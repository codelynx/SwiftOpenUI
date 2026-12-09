import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A ScrollView scrolls horizontally along `.horizontal`: a horizontal scroll
// bar, line/page/end scrolling, the wheel (Shift+wheel, or any wheel over a
// horizontal-only ScrollView) and the tilt wheel, and the offset kept across
// a parent rebuild. Win32 used to scroll vertically only (#287 prerequisite).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIHorizontalScrollTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, horizontalScrollTestProc, 98, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let horizontalScrollTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(timeoutMs: DWORD = 30) {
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

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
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

private func scrollView(in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { className(of: $0) == "SwiftUIScrollView" })
}

private func style(_ hwnd: HWND) -> LONG_PTR { GetWindowLongPtrW(hwnd, GWL_STYLE) }

/// The content's x relative to the scroll view's client area.
private func contentX(_ scroll: HWND) throws -> Int32 {
    let child = try XCTUnwrap(winScrollViewState(of: scroll)?.child)
    var r = RECT()
    GetWindowRect(child, &r)
    var pt = POINT(x: r.left, y: r.top)
    ScreenToClient(scroll, &pt)
    return pt.x
}

private func hScroll(_ scroll: HWND, _ code: Int32) {
    SendMessageW(scroll, UINT(WM_HSCROLL), WPARAM(code), 0)
}

private final class Probe {
    var tick: Binding<Int>?
}

private struct WideRow: View {
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<60, id: \.self) { Text("\($0)").frame(width: 40, height: 20) }
        }
    }
}

private struct HostedWideRow: View {
    let probe: Probe
    @State var tick = 0
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            Text("tick \(tick)")
            ScrollView(.horizontal) { WideRow() }
        }
    }
}

final class Win32HorizontalScrollTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func show<V: View>(_ view: V, width: Int32 = 400) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        SetWindowPos(root, nil, 0, 0, width, 300, UINT(SWP_NOZORDER))
        pump()
        return root
    }

    func testHorizontalScrollViewHasOnlyAHorizontalBar() throws {
        let root = try show(ScrollView(.horizontal) { WideRow() })
        let scroll = try scrollView(in: root)
        XCTAssertNotEqual(style(scroll) & LONG_PTR(WS_HSCROLL), 0)
        XCTAssertEqual(style(scroll) & LONG_PTR(WS_VSCROLL), 0)
        var si = SCROLLINFO()
        si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
        si.fMask = UINT(SIF_RANGE | SIF_PAGE)
        GetScrollInfo(scroll, INT(SB_HORZ), &si)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        XCTAssertEqual(si.nMax, state.contentWidth - 1)
        XCTAssertGreaterThan(state.contentWidth, Int32(si.nPage), "the content isn't wider than the view")
    }

    func testVerticalScrollViewHasNoHorizontalBar() throws {
        let root = try show(ScrollView { WideRow() })
        let scroll = try scrollView(in: root)
        XCTAssertEqual(style(scroll) & LONG_PTR(WS_HSCROLL), 0)
    }

    func testLinePageAndEndScrolling() throws {
        let root = try show(ScrollView(.horizontal) { WideRow() })
        let scroll = try scrollView(in: root)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        var client = RECT()
        GetClientRect(scroll, &client)
        hScroll(scroll, SB_LINERIGHT)
        XCTAssertEqual(state.scrollX, px(20, for: scroll))
        XCTAssertEqual(try contentX(scroll), -state.scrollX)
        hScroll(scroll, SB_PAGERIGHT)
        XCTAssertEqual(state.scrollX, px(20, for: scroll) + client.right)
        hScroll(scroll, SB_RIGHT)
        XCTAssertEqual(state.scrollX, state.contentWidth - client.right)
        XCTAssertEqual(try contentX(scroll), -state.scrollX)
        XCTAssertEqual(GetScrollPos(scroll, INT(SB_HORZ)), state.scrollX)
        hScroll(scroll, SB_LEFT)
        XCTAssertEqual(state.scrollX, 0)
        XCTAssertEqual(try contentX(scroll), 0)
    }

    /// The wheel over a horizontal-only ScrollView scrolls it sideways.
    func testWheelScrollsAHorizontalScrollViewSideways() throws {
        let root = try show(ScrollView(.horizontal) { WideRow() })
        let scroll = try scrollView(in: root)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        SendMessageW(scroll, UINT(WM_MOUSEWHEEL), WPARAM(UInt(UInt16(bitPattern: -120)) << 16), 0)
        XCTAssertEqual(state.scrollX, px(20, for: scroll))
        XCTAssertEqual(state.scrollY, 0)
        SendMessageW(scroll, UINT(WM_MOUSEHWHEEL), WPARAM(UInt(120) << 16), 0)
        XCTAssertEqual(state.scrollX, 2 * px(20, for: scroll))
    }

    /// Shift+wheel scrolls a two-axis ScrollView sideways; the plain wheel
    /// scrolls it vertically.
    func testShiftWheelScrollsATwoAxisScrollViewSideways() throws {
        let root = try show(ScrollView([.horizontal, .vertical]) {
            VStack { ForEach(0..<40, id: \.self) { _ in WideRow() } }
        }, width: 300)
        let scroll = try scrollView(in: root)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        let down = WPARAM(UInt(UInt16(bitPattern: -120)) << 16)
        SendMessageW(scroll, UINT(WM_MOUSEWHEEL), down, 0)
        XCTAssertEqual(state.scrollX, 0)
        XCTAssertGreaterThan(state.scrollY, 0)
        SendMessageW(scroll, UINT(WM_MOUSEWHEEL), down | WPARAM(MK_SHIFT), 0)
        XCTAssertEqual(state.scrollX, px(20, for: scroll))
    }

    /// The horizontal offset survives a parent rebuild.
    func testHorizontalOffsetSurvivesAParentRebuild() throws {
        let probe = Probe()
        let root = try show(HostedWideRow(probe: probe))
        let scroll = try scrollView(in: root)
        hScroll(scroll, SB_PAGERIGHT)
        let offset = try XCTUnwrap(winScrollViewState(of: scroll)).scrollX
        XCTAssertGreaterThan(offset, 0)
        probe.tick?.wrappedValue = 1
        pump()
        let rebuilt = try scrollView(in: root)
        XCTAssertNotEqual(rebuilt, scroll, "the rebuild didn't recreate the ScrollView")
        XCTAssertEqual(try XCTUnwrap(winScrollViewState(of: rebuilt)).scrollX, offset)
        XCTAssertEqual(try contentX(rebuilt), -offset)
    }

    /// A horizontal-only ScrollView is as tall as its content plus its bar,
    /// so the bar doesn't cover the content.
    func testHorizontalScrollViewLeavesRoomForItsBar() throws {
        let root = try show(ScrollView(.horizontal) { WideRow() })
        let scroll = try scrollView(in: root)
        var client = RECT()
        GetClientRect(scroll, &client)
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        XCTAssertGreaterThanOrEqual(client.bottom, state.contentHeight)
    }
}
