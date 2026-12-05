import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Issue #175: a DisclosureGroup without a binding keeps the expansion the
// user gave it across rebuilds, as in SwiftUI.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIDisclosureStateTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, disclosureStateProc, 96, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let disclosureStateProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// Clicks the group header whose text ends with `title`.
private func toggle(_ title: String, in root: HWND) throws {
    let header = try XCTUnwrap(descendants(of: root).first {
        let t = windowText(of: $0)
        return (t.hasPrefix("▶") || t.hasPrefix("▼")) && t.hasSuffix(title)
    }, "no header \(title) in \(texts(in: root))")
    XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(header))))
    pump()
}

private final class Probe {
    var count: Binding<Int>!
    var show: Binding<Bool>!
}

private struct Groups: View {
    let probe: Probe
    @State var count = 0
    @State var show = true
    var body: some View {
        let _ = { probe.count = $count; probe.show = $show }()
        VStack {
            Text("count \(count)")
            if show {
                DisclosureGroup("A") { Text("inside A") }
            }
            DisclosureGroup("B", isExpanded: true) { Text("inside B") }
        }
    }
}

private struct ChildGroup: View {
    @State var local = 0
    var body: some View {
        DisclosureGroup("C") { Text("inside C \(local)") }
    }
}

private struct ParentOfGroup: View {
    let probe: Probe
    @State var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        VStack {
            Text("parent \(count)")
            ChildGroup()
        }
    }
}

final class Win32DisclosureStateTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// Without a binding, a click expanded nothing on develop.
    func testClickExpandsAndCollapses() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Groups(probe: probe), in: testContext()))
        pump()
        XCTAssertFalse(texts(in: root).contains("inside A"))
        try toggle("A", in: root)
        XCTAssertTrue(texts(in: root).contains("inside A"), "\(texts(in: root))")
        try toggle("A", in: root)
        XCTAssertFalse(texts(in: root).contains("inside A"))
    }

    func testExpansionSurvivesRebuild() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Groups(probe: probe), in: testContext()))
        pump()
        try toggle("A", in: root)
        probe.count.wrappedValue = 1
        pump()
        probe.count.wrappedValue = 2
        pump()
        XCTAssertTrue(texts(in: root).contains("count 2"))
        XCTAssertTrue(texts(in: root).contains("inside A"), "expansion lost on rebuild: \(texts(in: root))")
    }

    /// `isExpanded: true` without a binding is the starting state; the user
    /// can still collapse it, and that sticks.
    func testInitialExpandedCanCollapse() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Groups(probe: probe), in: testContext()))
        pump()
        XCTAssertTrue(texts(in: root).contains("inside B"))
        try toggle("B", in: root)
        probe.count.wrappedValue = 1
        pump()
        XCTAssertFalse(texts(in: root).contains("inside B"))
    }

    /// Hidden and shown again, the group starts fresh, as in SwiftUI.
    func testHiddenGroupForgetsExpansion() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Groups(probe: probe), in: testContext()))
        pump()
        try toggle("A", in: root)
        probe.show.wrappedValue = false
        pump()
        probe.show.wrappedValue = true
        pump()
        XCTAssertFalse(texts(in: root).contains("inside A"))
    }

    /// A group inside a stateful child keeps its expansion when the parent
    /// rebuilds and recreates the child's host.
    func testExpansionSurvivesParentRebuild() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(ParentOfGroup(probe: probe), in: testContext()))
        pump()
        try toggle("C", in: root)
        XCTAssertTrue(texts(in: root).contains("inside C 0"))
        probe.count.wrappedValue = 1
        pump()
        XCTAssertTrue(texts(in: root).contains("parent 1"))
        XCTAssertTrue(texts(in: root).contains("inside C 0"), "\(texts(in: root))")
    }
}
