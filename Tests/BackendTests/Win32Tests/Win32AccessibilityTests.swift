import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIAccessibilityTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, accessibilityTestProc, 104, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let accessibilityTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func window(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { windowText(of: $0) == text }, "no \"\(text)\"")
}

private final class Probe {
    var name: Binding<String>?
    var count: Binding<Int>?
}

private struct Reidentified: View {
    let probe: Probe
    @State var name = "first-id"
    var body: some View {
        let _ = { probe.name = $name }()
        VStack {
            Text("identified").accessibilityIdentifier(name)
        }
    }
}

private struct Relabeled: View {
    let probe: Probe
    @State var name = "One"
    @State var count = 0
    var body: some View {
        let _ = { probe.name = $name; probe.count = $count }()
        VStack {
            Text("count \(count)").accessibilityLabel(name)
        }
    }
}

// `.accessibilityLabel` / `.accessibilityIdentifier` on Win32: the accessible
// name screen readers get and the AutomationId test tools find views by,
// read back here through IAccessible::get_accName and UI Automation.
final class Win32AccessibilityTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testTextKeepsItsTextAndGetsTheName() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("raw").accessibilityLabel("Friendly")
            Text("plain")
        }, in: testContext()))
        let labeled = try window("raw", in: root)
        XCTAssertEqual(win32AccessibleName(labeled), "Friendly")
        XCTAssertEqual(windowText(of: labeled), "raw", "the text shown is unchanged")
        XCTAssertEqual(win32AccessibleName(try window("plain", in: root)), "plain", "others keep their own")
    }

    func testIconOnlyButtonIsNamed() throws {
        let root = try XCTUnwrap(winRenderView(
            Button {} label: { Image(systemName: "trash") }.accessibilityLabel("Delete"),
            in: testContext()))
        let named = ([root] + descendants(of: root)).filter { win32AccessibleName($0) == "Delete" }
        XCTAssertEqual(named, [root], "the button's own window is named")
    }

    func testANewLabelReplacesTheOldOne() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Relabeled(probe: probe), in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 200, UINT(SWP_NOZORDER))
        pump()
        XCTAssertEqual(win32AccessibleName(try window("count 0", in: root)), "One")

        try XCTUnwrap(probe.name).wrappedValue = "Two"
        pump()
        XCTAssertEqual(win32AccessibleName(try window("count 0", in: root)), "Two")
    }

    func testTheSameLabelSurvivesAContentUpdate() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Relabeled(probe: probe), in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 200, UINT(SWP_NOZORDER))
        pump()
        try XCTUnwrap(probe.count).wrappedValue = 1
        pump()
        XCTAssertEqual(win32AccessibleName(try window("count 1", in: root)), "One")
    }

    // MARK: - accessibilityIdentifier

    func testIdentifierIsTheAutomationId() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("status").accessibilityIdentifier("status-row")
            Text("other")
        }, in: testContext()))
        XCTAssertEqual(win32AutomationId(try window("status", in: root)), "status-row")
        XCTAssertEqual(win32AutomationId(try window("other", in: root)), "")
        XCTAssertEqual(win32AccessibleName(try window("status", in: root)), "status", "the name is unchanged")
    }

    func testLabelAndIdentifierTogether() throws {
        let root = try XCTUnwrap(winRenderView(
            Text("both").accessibilityLabel("Both").accessibilityIdentifier("both-id"),
            in: testContext()))
        let text = try window("both", in: root)
        XCTAssertEqual(win32AccessibleName(text), "Both")
        XCTAssertEqual(win32AutomationId(text), "both-id")
    }

    func testANewIdentifierReplacesTheOldOne() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Reidentified(probe: probe), in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 200, UINT(SWP_NOZORDER))
        pump()
        XCTAssertEqual(win32AutomationId(try window("identified", in: root)), "first-id")
        try XCTUnwrap(probe.name).wrappedValue = "second-id"
        pump()
        XCTAssertEqual(win32AutomationId(try window("identified", in: root)), "second-id")
    }
}
