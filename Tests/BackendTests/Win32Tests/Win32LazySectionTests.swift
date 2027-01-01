import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A Section in a lazy stack or grid is split into header, item and footer
// rows (#287, docs/proposals/lazy-sections-pinned-views.md): a long
// section's items are built only as they scroll into view, and in a grid a
// header or footer takes a line of its own, each section starting a new line.

// MARK: - Harness

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILazySectionTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, lazySectionTestProc, 100, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let lazySectionTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func vsend(_ scroll: HWND, _ code: Int32) {
    SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(code), 0)
}

private func vpage(_ scroll: HWND, _ code: Int32) {
    var last: Int32 = -1
    var pages = 0
    while pages < 2000 {
        vsend(scroll, code)
        let pos = GetScrollPos(scroll, INT(SB_VERT))
        if pos == last { break }
        last = pos
        pages += 1
        if pages % 10 == 0 { pump(timeoutMs: 5) }
    }
    pump()
}

// MARK: - Views

private final class Probe {
    var built: Set<String> = []
    var proxy: ScrollViewProxy?
}

private struct Group: Identifiable {
    let id: String
    let items: [Int]
}

private struct Probed: View {
    let probe: Probe
    let text: String
    var body: some View {
        Text(text).onAppear { probe.built.insert(text) }
    }
}

/// Two long sections in a vertical lazy stack.
private struct SectionFeed: View {
    let probe: Probe
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            ScrollView {
                LazyVStack {
                    ForEach([Group(id: "a", items: Array(0..<500)), Group(id: "b", items: Array(1000..<1500))]) { group in
                        Section(header: "Header \(group.id)", footer: "Footer \(group.id)") {
                            ForEach(group.items, id: \.self) { Probed(probe: probe, text: "item \($0)") }
                        }
                    }
                }
            }
        }
    }
}

/// A three-column grid with two sections of four items.
private struct SectionGrid: View {
    var inScrollView = true
    var body: some View {
        let grid = LazyVGrid(columns: [GridItem(), GridItem(), GridItem()]) {
            Section("Header a") { ForEach(0..<4, id: \.self) { Text("cell \($0)") } }
            Section("Header b") { ForEach(10..<14, id: \.self) { Text("cell \($0)") } }
        }
        if inScrollView {
            ScrollView { grid }
        } else {
            grid
        }
    }
}

// MARK: - Tests

final class Win32LazySectionTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// A section of 500 items builds only what's in view; its header is at
    /// the top, above its first item.
    func testLongSectionStaysLazy() throws {
        let probe = Probe()
        let root = try show(SectionFeed(probe: probe))
        let scroll = try scrollView(in: root)
        XCTAssertEqual(winScrollViewState(of: scroll)?.isVirtual, true, "not in virtual mode")
        XCTAssertGreaterThan(probe.built.count, 3)
        XCTAssertLessThan(probe.built.count, 60, "built \(probe.built.count) items of a 500-item section")
        let header = frame(of: try textWindow("Header a", in: root), in: scroll)
        let first = frame(of: try textWindow("item 0", in: root), in: scroll)
        XCTAssertEqual(header.top, 0)
        XCTAssertGreaterThanOrEqual(first.top, header.bottom, "the header isn't above the first item")
    }

    /// At the end: the second section's last item and footer are built.
    func testScrollingReachesTheLastFooter() throws {
        let probe = Probe()
        let root = try show(SectionFeed(probe: probe))
        vpage(try scrollView(in: root), SB_PAGEDOWN)
        XCTAssertTrue(texts(in: root).contains("Footer b"))
        XCTAssertTrue(probe.built.contains("item 1499"))
        XCTAssertFalse(texts(in: root).contains("Header a"), "the first header wasn't destroyed")
    }

    /// ScrollViewReader finds an item in a section by its own id.
    func testScrollToAnItemInASection() throws {
        let probe = Probe()
        let root = try show(SectionFeed(probe: probe))
        XCTAssertFalse(probe.built.contains("item 1200"))
        try XCTUnwrap(probe.proxy).scrollTo(1200, anchor: .top)
        pump()
        let scroll = try scrollView(in: root)
        let top = frame(of: try textWindow("item 1200", in: root), in: scroll).top
        XCTAssertLessThanOrEqual(abs(top), 2, "item 1200 isn't at the top (at \(top))")
    }

    private func checkGridLines(_ root: HWND) throws {
        let reference = try XCTUnwrap(([root] + descendants(of: root)).first {
            winLazyStackState(of: $0) != nil || winLazyGridState(of: $0) != nil
        })
        func f(_ text: String) throws -> RECT { frame(of: try textWindow(text, in: root), in: reference) }
        let ha = try f("Header a"), c0 = try f("cell 0"), c1 = try f("cell 1"), c3 = try f("cell 3")
        let hb = try f("Header b"), c10 = try f("cell 10")
        // Cells are centered in their columns.
        func center(_ r: RECT) -> Int32 { (r.left + r.right) / 2 }
        XCTAssertGreaterThanOrEqual(c0.top, ha.bottom, "cell 0 isn't below its header")
        XCTAssertEqual(c1.top, c0.top, "cells 0 and 1 aren't on one line")
        XCTAssertGreaterThan(c1.left, c0.left)
        XCTAssertGreaterThan(c3.top, c0.top, "cell 3 isn't on the next line")
        XCTAssertLessThanOrEqual(abs(center(c3) - center(c0)), 1, "cell 3 isn't in the first column")
        XCTAssertGreaterThanOrEqual(hb.top, c3.bottom, "the second header isn't on a line of its own")
        XCTAssertGreaterThan(c10.top, hb.top)
        XCTAssertLessThanOrEqual(abs(center(c10) - center(c0)), 1, "the second section doesn't start a new line")
    }

    func testVirtualGridHeaderTakesItsOwnLine() throws {
        let root = try show(SectionGrid())
        XCTAssertEqual(winScrollViewState(of: try scrollView(in: root))?.isVirtual, true)
        try checkGridLines(root)
    }

    func testEagerGridHeaderTakesItsOwnLine() throws {
        let root = try show(SectionGrid(inScrollView: false))
        XCTAssertNil(([root] + descendants(of: root)).lazy.compactMap(winLazyStackState(of:)).first)
        try checkGridLines(root)
    }

    /// An eager Section shows a view header and a footer, view or string.
    func testEagerSectionShowsViewHeaderAndFooters() throws {
        let root = try show(VStack {
            Section { Text("body 1") } header: { Text("view header") } footer: { Text("view footer") }
            Section(header: "text header", footer: "text footer") { Text("body 2") }
            Section { Text("body 3") } footer: { Text("footer only") }
        })
        let shown = texts(in: root)
        for text in ["view header", "view footer", "body 1", "text header", "text footer", "body 2",
                     "body 3", "footer only"] {
            XCTAssertTrue(shown.contains(text), "\(text) is missing from \(shown)")
        }
        let scrollless = try XCTUnwrap(GetParent(try textWindow("body 1", in: root)))
        func top(_ text: String) throws -> Int32 { frame(of: try textWindow(text, in: root), in: scrollless).top }
        XCTAssertLessThan(try top("view header"), try top("body 1"))
        XCTAssertLessThan(try top("body 1"), try top("view footer"))
    }
}
