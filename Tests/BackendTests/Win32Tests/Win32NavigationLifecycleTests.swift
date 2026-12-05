import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Issue #173: does a rebuild fire .onAppear again? In SwiftUI it fires once,
// when the view enters the hierarchy, not on every update.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUINavLifecycleTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, navAppearProc, 95, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let navAppearProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func flatButton(in root: HWND, titled title: String) -> HWND? {
    descendants(of: root).first { hwnd in
        var ref: DWORD_PTR = 0
        guard GetWindowSubclass(hwnd, flatButtonProc, 48, &ref), ref != 0 else { return false }
        return Unmanaged<FlatButtonState>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
            .takeUnretainedValue().title == title
    }
}

private final class Log { var lines: [String] = []; var path: Binding<NavigationPath>! }

private struct Bound: View {
    let log: Log
    @State var path = NavigationPath()
    var body: some View {
        let _ = { log.path = $path }()
        NavigationStack(path: $path) {
            NavigationLink("go", value: 1)
                .navigationDestination(for: Int.self) { n in
                    VStack {
                        NavigationLink("next", value: n + 1)
                        Text("page \(n)")
                            .onAppear { log.lines.append("appear \(n)") }
                            .onDisappear { log.lines.append("disappear \(n)") }
                    }
                }
        }
    }
}

private func click(_ title: String, in root: HWND) throws {
    let link = try XCTUnwrap(flatButton(in: root, titled: title), "no \(title) link")
    SendMessageW(link, UINT(WM_LBUTTONDOWN), 0, 0)
    SendMessageW(link, UINT(WM_LBUTTONUP), 0, 0)
    pump(timeoutMs: 100)
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The live stack's context: the one window of the navigation container class.
private func liveNavigation(in root: HWND) -> Win32NavigationContext? {
    ([root] + descendants(of: root))
        .first { className(of: $0) == "SwiftUINavContainer" }
        .flatMap(navigationContext(of:))
}

private func navigationContext(of stack: HWND) -> Win32NavigationContext? {
    let raw = win32_GetWindowLongPtrW(stack, GWLP_USERDATA)
    guard raw != 0, let ptr = UnsafeRawPointer(bitPattern: Int(raw)) else { return nil }
    return Unmanaged<Win32NavigationContext>.fromOpaque(ptr).takeUnretainedValue()
}

/// #181: with a bound path, a NavigationLink click fired the page's
/// onAppear, then onDisappear, then onAppear again.
final class Win32NavigationLifecycleTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    func testClickWithBoundPathAppearsOnce() throws {
        let log = Log()
        let root = try XCTUnwrap(winRenderView(Bound(log: log), in: testContext()))
        pump()
        try click("go", in: root)
        XCTAssertEqual(log.lines, ["appear 1"])
        XCTAssertEqual(log.path.wrappedValue.count, 1)
    }

    /// Two pages of one type are two views: each appears, and popping the
    /// top one disappears only it.
    func testStackedPagesAreDistinct() throws {
        let log = Log()
        let root = try XCTUnwrap(winRenderView(Bound(log: log), in: testContext()))
        pump()
        try click("go", in: root)
        try click("next", in: root)
        XCTAssertEqual(log.lines, ["appear 1", "appear 2"])
        log.lines = []
        var path = log.path.wrappedValue
        path.removeLast()
        log.path.wrappedValue = path
        pump(timeoutMs: 100)
        XCTAssertEqual(log.lines, ["disappear 2"])
    }

    /// Back (the stack's pop) removes the page from the path; it
    /// disappears once and the stack shows one page fewer.
    func testBackWithBoundPathDisappearsOnce() throws {
        let log = Log()
        let root = try XCTUnwrap(winRenderView(Bound(log: log), in: testContext()))
        pump()
        try click("go", in: root)
        log.lines = []
        let nav = try XCTUnwrap(liveNavigation(in: root))
        XCTAssertEqual(nav.entries.count, 2)
        nav.pop()
        pump(timeoutMs: 100)
        XCTAssertEqual(log.lines, ["disappear 1"])
        XCTAssertTrue(log.path.wrappedValue.isEmpty)
    }

    func testPopToRootEmptiesThePath() throws {
        let log = Log()
        let root = try XCTUnwrap(winRenderView(Bound(log: log), in: testContext()))
        pump()
        try click("go", in: root)
        try click("next", in: root)
        log.lines = []
        let nav = try XCTUnwrap(liveNavigation(in: root))
        XCTAssertEqual(nav.entries.count, 3)
        nav.popToRoot()
        pump(timeoutMs: 100)
        XCTAssertEqual(log.lines, ["disappear 1", "disappear 2"])
        XCTAssertTrue(log.path.wrappedValue.isEmpty)
    }

    func testPathChangesInCodeFireOnce() throws {
        let log = Log()
        _ = try XCTUnwrap(winRenderView(Bound(log: log), in: testContext()))
        pump()
        var path = NavigationPath(); path.append(5)
        log.path.wrappedValue = path
        pump(timeoutMs: 100)
        XCTAssertEqual(log.lines, ["appear 5"])
        log.lines = []
        log.path.wrappedValue = NavigationPath()
        pump(timeoutMs: 100)
        XCTAssertEqual(log.lines, ["disappear 5"])
    }
}
