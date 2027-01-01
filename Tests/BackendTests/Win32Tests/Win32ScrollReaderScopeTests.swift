import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A ScrollViewProxy reaches only its own reader's content, as in SwiftUI
// (measured on macOS): readers nested in it included, the first match
// winning, never a view outside it or in a sheet opened from it.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIScrollReaderScopeTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, readerScopeTestProc, 96, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let readerScopeTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// The open windows the test window owns: sheets.
private func ownedWindows() -> [HWND] {
    var owned: [HWND] = []
    var window = GetTopWindow(nil)
    while let w = window {
        if GetWindow(w, UINT(GW_OWNER)) == testWindow, IsWindowVisible(w) { owned.append(w) }
        window = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    return owned
}

/// The scroll view showing the text `text`, in the root or a sheet.
private func scrollView(showing text: String, in root: HWND) throws -> HWND {
    let all = ([root] + ownedWindows()).flatMap { [$0] + descendants(of: $0) }
    let label = try XCTUnwrap(all.first { className(of: $0) == "Static" && windowText(of: $0) == text }, "no \"\(text)\"")
    var parent = GetParent(label)
    while let p = parent {
        if className(of: p) == "SwiftUIScrollView" { return p }
        parent = GetParent(p)
    }
    throw XCTSkip("\"\(text)\" isn't in a scroll view")
}

private func offset(of scroll: HWND) -> Int32 { winScrollViewState(of: scroll)?.scrollY ?? -1 }

/// Where `text` is in its scroll view's visible area; nil if it isn't built.
private func top(of text: String, in root: HWND) -> Int32? {
    let all = ([root] + ownedWindows()).flatMap { [$0] + descendants(of: $0) }
    guard let label = all.first(where: { className(of: $0) == "Static" && windowText(of: $0) == text }),
          let scroll = try? scrollView(showing: text, in: root) else { return nil }
    var r = RECT()
    GetWindowRect(label, &r)
    var pt = POINT(x: r.left, y: r.top)
    ScreenToClient(scroll, &pt)
    return pt.y
}

private func show<V: View>(_ view: V) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, 500, 300, UINT(SWP_NOZORDER))
    pump()
    return root
}

private final class Probe {
    var proxies: [String: ScrollViewProxy] = [:]
    var first: ScrollViewProxy?
    var generation: Binding<Int>?
}

/// A list of `count` texts "\(prefix) i", each with `.id(i)` unless
/// `ids` is false.
private struct Rows: View {
    let prefix: String
    var ids = true
    var count = 100
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { i in
                    if ids { Text("\(prefix) \(i)").frame(height: 30).id(i) } else { Text("\(prefix) \(i)").frame(height: 30) }
                }
            }
        }
        .frame(height: 200)
    }
}

private struct Reader<Content: View>: View {
    let name: String
    let probe: Probe
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxies[name] = proxy }()
            content()
        }
    }
}

final class Win32ScrollReaderScopeTests: XCTestCase {
    override func tearDown() {
        for sheet in ownedWindows() { DestroyWindow(sheet) }
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// 1. Two readers side by side, with the same ids: each proxy scrolls
    /// only its own list.
    func testSideBySideReadersScrollTheirOwnList() throws {
        let p = Probe()
        let root = try show(HStack {
            Reader(name: "L", probe: p) { Rows(prefix: "L") }
            Reader(name: "R", probe: p) { Rows(prefix: "R") }
        })
        let inset = try XCTUnwrap(top(of: "L 0", in: root)), right = try scrollView(showing: "R 0", in: root)
        try XCTUnwrap(p.proxies["L"]).scrollTo(50, anchor: .top)
        pump()
        XCTAssertEqual(top(of: "L 50", in: root), inset, "the left list didn't scroll to 50")
        XCTAssertEqual(offset(of: right), 0, "the left proxy scrolled the right list")
        try XCTUnwrap(p.proxies["R"]).scrollTo(70, anchor: .top)
        pump()
        XCTAssertEqual(top(of: "R 70", in: root), inset, "the right list didn't scroll to 70")
        XCTAssertEqual(top(of: "L 50", in: root), inset, "the right proxy moved the left list")
    }

    /// 2. A reader nested in another: the outer proxy reaches the inner
    /// list.
    func testOuterProxyReachesANestedReader() throws {
        let p = Probe()
        let root = try show(Reader(name: "outer", probe: p) {
            VStack {
                Text("top")
                Reader(name: "inner", probe: p) { Rows(prefix: "in") }
            }
        })
        let inset = try XCTUnwrap(top(of: "in 0", in: root))
        try XCTUnwrap(p.proxies["outer"]).scrollTo(40, anchor: .top)
        pump()
        XCTAssertEqual(top(of: "in 40", in: root), inset)
    }

    /// 2. An id outside the reader isn't reached.
    func testAnIDOutsideTheReaderIsNotReached() throws {
        let p = Probe()
        let root = try show(HStack {
            Reader(name: "mine", probe: p) { Rows(prefix: "mine", count: 10) }
            Rows(prefix: "other")
        })
        let other = try scrollView(showing: "other 0", in: root)
        try XCTUnwrap(p.proxies["mine"]).scrollTo(50, anchor: .top)
        pump()
        XCTAssertEqual(offset(of: other), 0, "a list outside the reader scrolled")
    }

    /// 2. An id in a sheet opened from the reader's content isn't reached.
    func testAnIDInASheetIsNotReached() throws {
        let p = Probe()
        let root = try show(Reader(name: "mine", probe: p) {
            Rows(prefix: "mine", count: 10)
                .sheet(isPresented: .constant(true)) { Rows(prefix: "sheet") }
        })
        let sheetList = try scrollView(showing: "sheet 0", in: root)
        try XCTUnwrap(p.proxies["mine"]).scrollTo(50, anchor: .top)
        pump()
        XCTAssertEqual(offset(of: sheetList), 0, "the sheet's list scrolled")
    }

    /// 2. Twice in the reader's content: the first match wins.
    func testTheFirstMatchWins() throws {
        let p = Probe()
        let root = try show(Reader(name: "mine", probe: p) {
            HStack { Rows(prefix: "first"); Rows(prefix: "second") }
        })
        let second = try scrollView(showing: "second 0", in: root)
        let inset = try XCTUnwrap(top(of: "first 0", in: root))
        try XCTUnwrap(p.proxies["mine"]).scrollTo(50, anchor: .top)
        pump()
        XCTAssertEqual(top(of: "first 50", in: root), inset, "the first list didn't scroll")
        XCTAssertEqual(offset(of: second), 0, "the second list scrolled")
    }

    /// 3. An id that is nowhere does nothing.
    func testAnIDThatIsNowhereDoesNothing() throws {
        let p = Probe()
        let root = try show(Reader(name: "mine", probe: p) { Rows(prefix: "mine") })
        let list = try scrollView(showing: "mine 0", in: root)
        try XCTUnwrap(p.proxies["mine"]).scrollTo("nowhere")
        try XCTUnwrap(p.proxies["mine"]).scrollTo(5000)
        pump()
        XCTAssertEqual(offset(of: list), 0)
    }

    /// 4. A proxy kept from before a rebuild reaches the new content: in a
    /// plain list with ids, and in a lazy one.
    func testAProxyFromBeforeARebuildFindsTheNewContent() throws {
        for lazy in [false, true] {
            let p = Probe()
            let root = try show(Rebuilding(probe: p, lazy: lazy))
            let kept = try XCTUnwrap(p.first)
            p.generation?.wrappedValue = 1
            pump()
            let inset = try XCTUnwrap(top(of: "b 0", in: root), "lazy \(lazy): the content wasn't rebuilt")
            kept.scrollTo(50, anchor: .top)
            pump()
            XCTAssertEqual(top(of: "b 50", in: root), inset, "lazy \(lazy): the kept proxy didn't scroll the new list")
            DestroyWindow(root)
            pump()
        }
    }

    /// The id table forgets a window when it is destroyed: closing a list
    /// of many marked rows brings it back to its earlier size, and so does
    /// rebuilding it.
    func testTheIDTableForgetsDestroyedWindows() throws {
        pump()
        let before = win32ScrollTargetCount
        let p = Probe()
        let root = try show(Rebuilding(probe: p, lazy: false, count: 500))
        XCTAssertGreaterThanOrEqual(win32ScrollTargetCount, before + 500, "the rows weren't marked")
        let shown = win32ScrollTargetCount
        p.generation?.wrappedValue = 1
        pump()
        XCTAssertNotNil(top(of: "b 0", in: root), "the content wasn't rebuilt")
        XCTAssertEqual(win32ScrollTargetCount, shown, "a rebuild left the old rows' entries")
        DestroyWindow(root)
        pump()
        XCTAssertEqual(win32ScrollTargetCount, before, "closing the list left entries")
    }

    /// A lazy list's rows with .id() are marked while built, and forgotten
    /// when they scroll out and are destroyed.
    func testALazyListLeavesNoEntriesBehind() throws {
        pump()
        let before = win32ScrollTargetCount
        let p = Probe()
        let root = try show(Reader(name: "mine", probe: p) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<2000, id: \.self) { Text("lazy \($0)").frame(height: 30).id($0) }
                }
            }
            .frame(height: 200)
        })
        let shown = win32ScrollTargetCount - before
        XCTAssertGreaterThan(shown, 0, "no built row was marked")
        for target in [500, 1000, 1999, 0] {
            try XCTUnwrap(p.proxies["mine"]).scrollTo(target, anchor: .top)
            pump()
        }
        XCTAssertLessThan(win32ScrollTargetCount - before, shown * 3, "rows scrolled out left entries")
        DestroyWindow(root)
        pump()
        XCTAssertEqual(win32ScrollTargetCount, before, "closing the list left entries")
    }

    /// 5. A ForEach in a plain VStack, without .id(): its rows are found by
    /// their element's id.
    func testAForEachRowWithoutAnIDIsFoundByItsElement() throws {
        let p = Probe()
        let root = try show(Reader(name: "mine", probe: p) { Rows(prefix: "row", ids: false) })
        let inset = try XCTUnwrap(top(of: "row 0", in: root))
        try XCTUnwrap(p.proxies["mine"]).scrollTo(50, anchor: .top)
        pump()
        XCTAssertEqual(top(of: "row 50", in: root), inset)
    }
}

/// Its list's rows are "a i" at first, "b i" once `generation` is 1: a
/// new list in place of the old.
private struct Rebuilding: View {
    let probe: Probe
    let lazy: Bool
    var count = 100
    @State var generation = 0
    var body: some View {
        let _ = { probe.generation = $generation }()
        ScrollViewReader { proxy in
            let _ = { if probe.first == nil { probe.first = proxy } }()
            if generation == 0 { list("a") } else { list("b") }
        }
    }

    @ViewBuilder private func list(_ prefix: String) -> some View {
        if lazy {
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(0..<100, id: \.self) { Text("\(prefix) \($0)").frame(height: 30) } }
            }
            .frame(height: 200)
        } else {
            Rows(prefix: prefix, count: count)
        }
    }
}
