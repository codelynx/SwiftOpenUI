import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #290: only the selected tab's views appear. Switching tabs runs the old
// tab's onDisappear and the new tab's onAppear; a tab never shown runs
// neither. A tab's state survives switching away and back, and a parent
// rebuild makes nothing appear again.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITabViewLifecycleTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, tabLifecycleTestProc, 96, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let tabLifecycleTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// Whether `hwnd` and its ancestors up to `root` are visible (the test
/// window itself isn't shown).
private func isShown(_ hwnd: HWND, in root: HWND) -> Bool {
    var current: HWND? = hwnd
    while let c = current {
        if GetWindowLongPtrW(c, GWL_STYLE) & LONG_PTR(WS_VISIBLE) == 0 { return false }
        if c == root { return true }
        current = GetParent(c)
    }
    return true
}

/// The texts that are on screen: visible Static windows.
private func visibleTexts(in root: HWND) -> [String] {
    descendants(of: root)
        .filter { className(of: $0) == "Static" && isShown($0, in: root) }
        .map(windowText)
}

private final class Probe {
    var events: [String] = []
    var parent: Binding<Int>?
    var show: Binding<Bool>?
    var counter: Binding<Int>?
}

private struct Page: View {
    let name: String
    let probe: Probe
    var body: some View {
        Text("page \(name)")
            .onAppear { probe.events.append("appear \(name)") }
            .onDisappear { probe.events.append("disappear \(name)") }
    }
}

/// A stateful page: its own @State, and its own appear/disappear.
private struct CounterPage: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counter = $n }()
        Text("count \(n)")
            .onAppear { probe.events.append("appear C") }
            .onDisappear { probe.events.append("disappear C") }
    }
}

private struct Tabs: View {
    let probe: Probe
    var initialTab: Int? = nil
    @State var tick = 0
    @State var shown = true
    var body: some View {
        let _ = { probe.parent = $tick; probe.show = $shown }()
        VStack {
            Text("tick \(tick)")
            if shown {
                TabView(initialTab: initialTab) {
                    Tab("A") { Page(name: "A", probe: probe) }
                    Tab("B") { Page(name: "B", probe: probe) }
                    Tab("C") { CounterPage(probe: probe) }
                }
            }
        }
    }
}

final class Win32TabViewLifecycleTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func show(_ probe: Probe, initialTab: Int? = nil) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(Tabs(probe: probe, initialTab: initialTab), in: testContext()))
        SetWindowPos(root, nil, 0, 0, 500, 300, UINT(SWP_NOZORDER))
        pump()
        return root
    }

    private func click(_ title: String, in root: HWND) throws {
        let button = try XCTUnwrap(descendants(of: root).first {
            className(of: $0) == "Button" && windowText(of: $0) == title
        }, "no tab \(title)")
        XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(button))))
        pump()
    }

    private func set<T>(_ binding: Binding<T>?, _ value: T) {
        binding?.wrappedValue = value
        pump()
    }

    func testOnlyTheSelectedTabAppears() throws {
        let probe = Probe()
        let root = try show(probe)
        XCTAssertEqual(probe.events, ["appear A"])
        XCTAssertTrue(visibleTexts(in: root).contains("page A"))
        XCTAssertFalse(visibleTexts(in: root).contains("page B"))
    }

    func testInitialTabIsTheOneThatAppears() throws {
        let probe = Probe()
        _ = try show(probe, initialTab: 1)
        XCTAssertEqual(probe.events, ["appear B"])
    }

    func testSwitchingTabsDisappearsAndAppears() throws {
        let probe = Probe()
        let root = try show(probe)
        try click("B", in: root)
        XCTAssertEqual(probe.events, ["appear A", "disappear A", "appear B"])
        XCTAssertTrue(visibleTexts(in: root).contains("page B"))
        XCTAssertFalse(visibleTexts(in: root).contains("page A"))
        try click("A", in: root)
        XCTAssertEqual(probe.events, ["appear A", "disappear A", "appear B", "disappear B", "appear A"])
        XCTAssertTrue(visibleTexts(in: root).contains("page A"))
    }

    func testClickingTheSelectedTabDoesNothing() throws {
        let probe = Probe()
        let root = try show(probe)
        try click("A", in: root)
        XCTAssertEqual(probe.events, ["appear A"])
    }

    /// A tab's @State survives switching away and back.
    func testTabStateSurvivesSwitching() throws {
        let probe = Probe()
        let root = try show(probe)
        try click("C", in: root)
        set(probe.counter, 5)
        XCTAssertTrue(visibleTexts(in: root).contains("count 5"), "\(visibleTexts(in: root))")
        try click("A", in: root)
        try click("C", in: root)
        XCTAssertTrue(visibleTexts(in: root).contains("count 5"), "\(visibleTexts(in: root))")
        XCTAssertEqual(probe.events, ["appear A", "disappear A", "appear C",
                                      "disappear C", "appear A", "disappear A", "appear C"])
    }

    /// A parent rebuild keeps the selected tab, and nothing appears again.
    func testParentRebuildAppearsNothingAgain() throws {
        let probe = Probe()
        let root = try show(probe)
        try click("B", in: root)
        set(probe.parent, 1)
        XCTAssertTrue(visibleTexts(in: root).contains("tick 1"))
        XCTAssertTrue(visibleTexts(in: root).contains("page B"), "\(visibleTexts(in: root))")
        XCTAssertEqual(probe.events, ["appear A", "disappear A", "appear B"])
        // Switching still works after the rebuild.
        try click("A", in: root)
        XCTAssertEqual(probe.events, ["appear A", "disappear A", "appear B", "disappear B", "appear A"])
    }

    /// The TabView going away: only the shown tab's views disappear.
    func testRemovingTheTabViewDisappearsTheShownTab() throws {
        let probe = Probe()
        let root = try show(probe)
        try click("B", in: root)
        set(probe.show, false)
        XCTAssertEqual(probe.events, ["appear A", "disappear A", "appear B", "disappear B"])
        _ = root
    }
}
