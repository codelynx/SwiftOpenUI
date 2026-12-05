import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Issue #223: a TabView without a selection binding keeps the tab the user
// picked across a parent rebuild, as in SwiftUI, and honors initialTab.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITabSelectionTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, tabSelectionProc, 99, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let tabSelectionProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// Texts the user can see: in visible windows only (hidden tab pages excluded).
private func visibleTexts(in root: HWND) -> [String] {
    descendants(of: root).filter { IsWindowVisible($0) }.map(windowText(of:)).filter { !$0.isEmpty }
}

private func pick(_ title: String, in root: HWND) throws {
    let button = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == title },
                               "no tab button \(title) in \(texts(in: root))")
    XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(button))))
    pump()
}

private final class Probe {
    var parent: Binding<Int>!
    var identity: Binding<Int>!
    var tabCount: Binding<Int>!
}

private struct Tabs: View {
    let probe: Probe
    let initialTab: Int?
    @State var parent = 0
    @State var identity = 0
    @State var tabCount = 3
    var body: some View {
        let _ = { probe.parent = $parent; probe.identity = $identity; probe.tabCount = $tabCount }()
        VStack {
            // Structural: a parent change adds rows above the TabView.
            ForEach(0..<parent, id: \.self) { Text("row \($0)") }
            TabView(initialTab: initialTab) {
                Tab("One") { Text("page one") }
                Tab("Two") { Text("page two") }
                if tabCount > 2 {
                    Tab("Three") { Text("page three") }
                }
            }
            .id(identity)
        }
    }
}

final class Win32TabSelectionTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    private func render(initialTab: Int? = nil) throws -> (Probe, HWND) {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Tabs(probe: probe, initialTab: initialTab), in: testContext()))
        ShowWindow(testWindow, SW_SHOWNA)
        pump()
        return (probe, root)
    }

    private func shownPage(_ root: HWND) -> [String] {
        visibleTexts(in: root).filter { $0.hasPrefix("page ") }
    }

    func testFirstTabByDefault() throws {
        let (_, root) = try render()
        XCTAssertEqual(shownPage(root), ["page one"])
    }

    func testPickSwitchesPage() throws {
        let (_, root) = try render()
        try pick("Two", in: root)
        XCTAssertEqual(shownPage(root), ["page two"])
    }

    /// Develop showed the first tab again after every parent rebuild.
    func testPickedTabSurvivesParentRebuild() throws {
        let (probe, root) = try render()
        try pick("Three", in: root)
        probe.parent.wrappedValue = 1
        pump()
        probe.parent.wrappedValue = 2
        pump()
        XCTAssertTrue(texts(in: root).contains("row 1"), "no structural rebuild")
        XCTAssertEqual(shownPage(root), ["page three"])
    }

    /// Develop ignored initialTab.
    func testInitialTabShownFirst() throws {
        let (_, root) = try render(initialTab: 1)
        XCTAssertEqual(shownPage(root), ["page two"])
    }

    func testPickedTabWinsOverInitialTabAfterRebuild() throws {
        let (probe, root) = try render(initialTab: 1)
        try pick("One", in: root)
        probe.parent.wrappedValue = 1
        pump()
        XCTAssertEqual(shownPage(root), ["page one"])
    }

    /// A new identity is a new TabView: it starts at initialTab.
    func testNewIdentityStartsAtInitialTab() throws {
        let (probe, root) = try render(initialTab: 1)
        try pick("Three", in: root)
        probe.identity.wrappedValue = 1
        pump()
        XCTAssertEqual(shownPage(root), ["page two"])
    }

    /// A kept tab that no longer exists falls back to initialTab (or the first).
    func testRemovedTabFallsBack() throws {
        let (probe, root) = try render()
        try pick("Three", in: root)
        probe.tabCount.wrappedValue = 2
        pump()
        XCTAssertEqual(shownPage(root), ["page one"])
    }
}
