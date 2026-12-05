import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #193: a page pushed by a closure NavigationLink (or by value with no
// bound path) survives a rebuild that recreates the stack, as in SwiftUI.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUINavMemoryTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, navMemoryProc, 99, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let navMemoryProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private final class Log {
    var lines: [String] = []
    var count: Binding<Int>!
    var pageCount: Binding<Int>?
}

private struct Detail: View {
    let log: Log
    @State var n = 0
    var body: some View {
        let _ = { log.pageCount = $n }()
        Text("detail \(n)")
            .onAppear { log.lines.append("appear detail") }
            .onDisappear { log.lines.append("disappear detail") }
    }
}

private struct Closure: View {
    let log: Log
    @State var count = 0
    var body: some View {
        let _ = { log.count = $count }()
        VStack {
            // A structural change on every count.
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            NavigationStack {
                NavigationLink("open") { Detail(log: log) }
                    .navigationTitle("Home")
            }
        }
    }
}

private struct Unbound: View {
    let log: Log
    @State var count = 0
    var body: some View {
        let _ = { log.count = $count }()
        VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            NavigationStack {
                NavigationLink("go", value: 7)
                    .navigationDestination(for: Int.self) { n in Text("value page \(n)") }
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

/// Texts of visible windows only: a hidden page doesn't count as shown.
private func visibleTexts(in root: HWND) -> [String] {
    descendants(of: root).filter { IsWindowVisible($0) }.map(windowText(of:)).filter { !$0.isEmpty }
}

final class Win32NavigationMemoryTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    private func render<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        ShowWindow(testWindow, SW_SHOWNOACTIVATE)
        pump()
        return root
    }

    /// On develop the page disappeared with the rebuild.
    func testClosurePageSurvivesParentRebuild() throws {
        let log = Log()
        let root = try render(Closure(log: log))
        try click("open", in: root)
        XCTAssertTrue(visibleTexts(in: root).contains("detail 0"), "\(visibleTexts(in: root))")
        log.count.wrappedValue = 1
        pump(timeoutMs: 100)
        log.count.wrappedValue = 2
        pump(timeoutMs: 100)
        XCTAssertTrue(visibleTexts(in: root).contains("detail 0"), "page lost: \(visibleTexts(in: root))")
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 2)
        // Built inside the rebuild, it appeared once, and rebuilds don't
        // make it appear again.
        XCTAssertEqual(log.lines, ["appear detail"])
    }

    /// The page's own @State survives the rebuild too.
    func testClosurePageKeepsItsState() throws {
        let log = Log()
        let root = try render(Closure(log: log))
        try click("open", in: root)
        log.pageCount?.wrappedValue = 5
        pump(timeoutMs: 100)
        XCTAssertTrue(visibleTexts(in: root).contains("detail 5"))
        log.count.wrappedValue = 1
        pump(timeoutMs: 100)
        XCTAssertTrue(visibleTexts(in: root).contains("detail 5"), "\(visibleTexts(in: root))")
    }

    /// Back removes it for good: a later rebuild doesn't bring it back.
    func testBackForgetsThePage() throws {
        let log = Log()
        let root = try render(Closure(log: log))
        try click("open", in: root)
        let navigation = try XCTUnwrap(liveNavigation(in: root))
        navigation.pop()
        pump(timeoutMs: 100)
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        XCTAssertEqual(log.lines, ["appear detail", "disappear detail"])
        log.count.wrappedValue = 1
        pump(timeoutMs: 100)
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        XCTAssertFalse(visibleTexts(in: root).contains("detail 0"))
    }

    func testPopToRootForgetsThePages() throws {
        let log = Log()
        let root = try render(Closure(log: log))
        try click("open", in: root)
        try XCTUnwrap(liveNavigation(in: root)).popToRoot()
        pump(timeoutMs: 100)
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
        log.count.wrappedValue = 1
        pump(timeoutMs: 100)
        XCTAssertEqual(liveNavigation(in: root)?.entries.count, 1)
    }

    /// A value pushed with no bound path is kept the same way.
    func testUnboundValuePageSurvivesParentRebuild() throws {
        let log = Log()
        let root = try render(Unbound(log: log))
        try click("go", in: root)
        XCTAssertTrue(visibleTexts(in: root).contains("value page 7"), "\(visibleTexts(in: root))")
        log.count.wrappedValue = 1
        pump(timeoutMs: 100)
        XCTAssertTrue(visibleTexts(in: root).contains("value page 7"), "page lost: \(visibleTexts(in: root))")
    }
}
