import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITextSelectionTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, textSelectionTestProc, 105, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let textSelectionTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func classOf(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func style(_ hwnd: HWND) -> LONG_PTR { win32_GetWindowLongPtrW(hwnd, GWL_STYLE) }
private func height(_ hwnd: HWND) -> Int32 { var r = RECT(); GetWindowRect(hwnd, &r); return r.bottom - r.top }
private func width(_ hwnd: HWND) -> Int32 { var r = RECT(); GetWindowRect(hwnd, &r); return r.right - r.left }

private func clipboardText() -> String? {
    guard OpenClipboard(nil) else { return nil }
    defer { CloseClipboard() }
    guard let handle = GetClipboardData(UINT(CF_UNICODETEXT)),
          let pointer = GlobalLock(handle) else { return nil }
    defer { GlobalUnlock(handle) }
    return String(decodingCString: pointer.assumingMemoryBound(to: WCHAR.self), as: UTF16.self)
}

private final class Probe {
    var selectable: Binding<Bool>?
    var count: Binding<Int>?
}

private struct Toggled: View {
    let probe: Probe
    @State var selectable = false
    @State var count = 0
    var body: some View {
        let _ = { probe.selectable = $selectable; probe.count = $count }()
        VStack {
            Text("toggled").textSelection(selectable ? .enabled : .disabled)
            TextField("Name", text: .constant("field text"))
            Text("count \(count)")
        }
    }
}

private let long = "The quick brown fox jumps over the lazy dog again and again"

// `.textSelection(.enabled)` on Win32: each Text below is a read-only
// Edit, which the user can select in and copy from.
final class Win32TextSelectionTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testSelectableTextIsAReadOnlyEdit() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("Copy me").textSelection(.enabled)
            Text("Plain").textSelection(.disabled)
            Text("Default")
        }, in: testContext()))
        let selectable = try window("Copy me", in: root)
        XCTAssertEqual(classOf(selectable), "Edit")
        XCTAssertNotEqual(style(selectable) & LONG_PTR(ES_READONLY), 0)
        XCTAssertNotEqual(style(selectable) & LONG_PTR(ES_MULTILINE), 0)
        XCTAssertEqual(style(selectable) & LONG_PTR(WS_TABSTOP), 0, "not a tab stop")
        let margins = SendMessageW(selectable, UINT(EM_GETMARGINS), 0, 0)
        XCTAssertEqual(margins, 0, "no margins after its font is set, so its text sits where a Static's does")
        XCTAssertEqual(classOf(try window("Plain", in: root)), "Static")
        XCTAssertEqual(classOf(try window("Default", in: root)), "Static")
    }

    func testSelectAndCopy() throws {
        let root = try XCTUnwrap(winRenderView(Text("Copy me").textSelection(.enabled), in: testContext()))
        let edit = try window("Copy me", in: root)
        SendMessageW(edit, UINT(EM_SETSEL), 0, 4)
        SendMessageW(edit, UINT(WM_COPY), 0, 0)
        XCTAssertEqual(clipboardText(), "Copy")
        // Read-only: typing changes nothing.
        SendMessageW(edit, UINT(WM_CHAR), WPARAM(UInt8(ascii: "x")), 0)
        XCTAssertEqual(windowText(of: edit), "Copy me")
    }

    func testReachesNestedTextAndDisabledTurnsItOff() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("outer")
            HStack {
                Text("inner")
                Text("off").textSelection(.disabled)
            }
        }.textSelection(.enabled), in: testContext()))
        XCTAssertEqual(classOf(try window("outer", in: root)), "Edit")
        XCTAssertEqual(classOf(try window("inner", in: root)), "Edit")
        XCTAssertEqual(classOf(try window("off", in: root)), "Static")
    }

    func testWrapsFontsAndAligns() throws {
        let root = try XCTUnwrap(winRenderView(VStack(spacing: 0) {
            Text(long).textSelection(.enabled)
            Text("Big").font(.largeTitle).textSelection(.enabled)
            Text("Small").textSelection(.enabled)
            Text("centered").multilineTextAlignment(.center).textSelection(.enabled)
        }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 150, 400, UINT(SWP_NOZORDER))
        pump()
        let text = try window(long, in: root), small = try window("Small", in: root)
        XCTAssertGreaterThan(height(text), height(small) + 10, "wraps at 150 px")
        XCTAssertGreaterThan(height(try window("Big", in: root)), height(small), "measured in its font")
        let centered = try window("centered", in: root)
        XCTAssertNotEqual(style(centered) & LONG_PTR(ES_CENTER), 0)
        XCTAssertNotEqual(style(centered) & LONG_PTR(ES_MULTILINE), 0, "still multi-line")
    }

    func testSelectableTextFitsItsLine() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("1.2.3").textSelection(.enabled)
            Text("AA:BB:CC:DD:EE:FF").foregroundStyle(.secondary).textSelection(.enabled)
        }, in: testContext()))
        for text in ["1.2.3", "AA:BB:CC:DD:EE:FF"] {
            XCTAssertEqual(SendMessageW(try window(text, in: root), UINT(EM_GETLINECOUNT), 0, 0), 1, text)
        }
    }

    /// A selectable Text isn't an input: the host's input state counts the
    /// TextField only.
    func testNotCountedAsAnInput() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Toggled(probe: probe), in: testContext()))
        try XCTUnwrap(probe.selectable).wrappedValue = true
        pump()
        XCTAssertEqual(classOf(try window("toggled", in: root)), "Edit")
        let state = saveInputState(in: root)
        XCTAssertEqual(state.editStates.count, 1, "only the TextField")
    }

    func testChangingSelectabilityRecreatesTheText() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Toggled(probe: probe), in: testContext()))
        XCTAssertEqual(classOf(try window("toggled", in: root)), "Static")
        try XCTUnwrap(probe.selectable).wrappedValue = true
        pump()
        XCTAssertEqual(classOf(try window("toggled", in: root)), "Edit")
        try XCTUnwrap(probe.count).wrappedValue = 1
        pump()
        XCTAssertEqual(classOf(try window("toggled", in: root)), "Edit", "kept selectable through another update")
        XCTAssertNoThrow(try window("count 1", in: root))
    }
}
