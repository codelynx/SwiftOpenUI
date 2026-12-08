import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Issue #220: a ScrollView (and List / LazyVStack, which render through it)
// keeps the offset the user scrolled to across a parent rebuild, as in SwiftUI.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIScrollKeepTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, scrollKeepProc, 98, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let scrollKeepProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func texts(in root: HWND) -> [String] {
    descendants(of: root).map(windowText(of:)).filter { !$0.isEmpty }
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 128)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The innermost scroll view: a LazyVStack outside a ScrollView wraps
/// itself in one, so the innermost one is the one that scrolls.
private func scroller(in root: HWND) throws -> HWND {
    try XCTUnwrap(descendants(of: root).last { className(of: $0) == "SwiftUIScrollView" }, "no scroll view")
}

private func scrollPos(_ hwnd: HWND) -> Int32 {
    var si = SCROLLINFO()
    si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
    si.fMask = UINT(SIF_POS)
    GetScrollInfo(hwnd, INT(SB_VERT), &si)
    return si.nPos
}

/// The content's offset in the scroll view: what the user sees.
private func contentOffset(_ scroller: HWND) -> Int32 {
    // In virtual mode (#287) the content window doesn't move; the rows do.
    // The rows ("row k") are all one height, so row k's content y is k
    // times that height, and the offset is that minus where row k is shown.
    if winScrollViewState(of: scroller)?.isVirtual == true {
        var shown: [(index: Int32, top: Int32)] = []
        for hwnd in descendants(of: scroller) {
            let text = windowText(of: hwnd)
            guard text.hasPrefix("row "), let k = Int32(text.dropFirst(4)) else { continue }
            var r = RECT()
            GetWindowRect(hwnd, &r)
            var pt = POINT(x: r.left, y: r.top)
            ScreenToClient(scroller, &pt)
            shown.append((k, pt.y))
        }
        shown.sort { $0.index < $1.index }
        guard shown.count >= 2, shown[1].index == shown[0].index + 1 else { return -1 }
        let height = shown[1].top - shown[0].top
        return shown[0].index * height - shown[0].top
    }
    guard let child = GetWindow(scroller, UINT(GW_CHILD)) else { return 0 }
    var outer = RECT(), inner = RECT()
    GetWindowRect(scroller, &outer)
    GetWindowRect(child, &inner)
    var pt = POINT(x: inner.left, y: inner.top)
    ScreenToClient(scroller, &pt)
    return -pt.y
}

private func pageDown(_ scroller: HWND, times: Int) {
    for _ in 0..<times { SendMessageW(scroller, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0) }
}

private final class Probe {
    var parent: Binding<Int>!
    var identity: Binding<Int>!
    var rows: Binding<Int>!
}

private enum Kind { case scrollView, list, lazyVStack }

private struct Scroller: View {
    let probe: Probe
    let kind: Kind
    @State var parent = 0
    @State var identity = 0
    @State var rows = 100
    var body: some View {
        let _ = { probe.parent = $parent; probe.identity = $identity; probe.rows = $rows }()
        VStack {
            // Structural: a parent change adds a view above the scroller.
            if parent > 0 { Text("rebuild \(parent)") }
            content.id(identity)
        }
    }

    @ViewBuilder var content: some View {
        switch kind {
        case .scrollView: ScrollView { VStack { ForEach(0..<rows, id: \.self) { Text("row \($0)") } } }
        case .list: List { ForEach(0..<rows, id: \.self) { Text("row \($0)") } }
        case .lazyVStack: ScrollView { LazyVStack(Array(0..<rows)) { Text("row \($0)") } }
        }
    }
}

final class Win32ScrollKeepTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    private func assertOffsetKept(_ kind: Kind, line: UInt = #line) throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Scroller(probe: probe, kind: kind), in: testContext()))
        pump()
        let before = try scroller(in: root)
        pageDown(before, times: 3)
        let offset = scrollPos(before)
        XCTAssertGreaterThan(offset, 100, "\(kind) didn't scroll", line: line)
        probe.parent.wrappedValue = 1
        pump()
        probe.parent.wrappedValue = 2
        pump()
        XCTAssertTrue(texts(in: root).contains("rebuild 2"), "no structural rebuild", line: line)
        let after = try scroller(in: root)
        XCTAssertNotEqual(after, before, "the rebuild didn't recreate the scroll view", line: line)
        XCTAssertEqual(scrollPos(after), offset, "\(kind): scroll bar position not kept", line: line)
        XCTAssertEqual(contentOffset(after), offset, "\(kind): content offset not kept", line: line)
    }

    func testScrollViewKeepsOffset() throws { try assertOffsetKept(.scrollView) }
    func testListKeepsOffset() throws { try assertOffsetKept(.list) }
    func testLazyVStackKeepsOffset() throws { try assertOffsetKept(.lazyVStack) }

    /// A scroll view with a new identity is a new scroll view: it starts at
    /// the top.
    func testNewIdentityStartsAtTheTop() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Scroller(probe: probe, kind: .scrollView), in: testContext()))
        pump()
        pageDown(try scroller(in: root), times: 3)
        probe.identity.wrappedValue = 1
        pump()
        XCTAssertEqual(scrollPos(try scroller(in: root)), 0)
        XCTAssertEqual(contentOffset(try scroller(in: root)), 0)
    }

    /// Scrolled back to the top, it stays there.
    func testScrolledBackToTopStaysAtTop() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Scroller(probe: probe, kind: .scrollView), in: testContext()))
        pump()
        let s = try scroller(in: root)
        pageDown(s, times: 3)
        SendMessageW(s, UINT(WM_VSCROLL), WPARAM(SB_THUMBPOSITION), 0)
        XCTAssertEqual(scrollPos(s), 0)
        probe.parent.wrappedValue = 1
        pump()
        XCTAssertEqual(scrollPos(try scroller(in: root)), 0)
    }

    /// Content that got shorter clamps the kept offset to the new end.
    func testShorterContentClampsOffset() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Scroller(probe: probe, kind: .scrollView), in: testContext()))
        pump()
        let s = try scroller(in: root)
        pageDown(s, times: 50) // to the end
        let end = scrollPos(s)
        probe.rows.wrappedValue = 30
        pump()
        let after = try scroller(in: root)
        var rect = RECT()
        GetClientRect(after, &rect)
        var si = SCROLLINFO()
        si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
        si.fMask = UINT(SIF_RANGE | SIF_PAGE | SIF_POS)
        GetScrollInfo(after, INT(SB_VERT), &si)
        let maxScroll = max(0, si.nMax + 1 - Int32(si.nPage))
        XCTAssertLessThan(maxScroll, end, "content didn't get shorter")
        XCTAssertEqual(si.nPos, maxScroll)
        XCTAssertEqual(contentOffset(after), maxScroll)
    }
}
