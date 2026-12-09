import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIExitCommandTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, exitCommandTestProc, 103, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let exitCommandTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private final class Counter {
    var count = 0
}

/// Render `view` with the test window as its window, as a real window's
/// content is, so the message pump's dispatch finds its shortcuts.
private func renderInWindow(_ view: some View) throws -> HWND {
    let previous = getCurrentEnvironment()
    var env = previous
    _ = testContext()
    env.windowID = Int(bitPattern: testWindow)
    setCurrentEnvironment(env)
    defer { setCurrentEnvironment(previous) }
    return try XCTUnwrap(winRenderView(view, in: testContext()))
}

/// A key press as the message pump dispatches it, from `hwnd`.
private func press(_ vk: Int32, in hwnd: HWND) -> Bool {
    win32DispatchKeyboardShortcut(wParam: WPARAM(vk), hwnd: hwnd)
}

// `.onExitCommand` on Win32: an Escape shortcut in the window's registry.
final class Win32OnExitCommandTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testEscapeRunsTheAction() throws {
        let counter = Counter()
        let root = try renderInWindow(VStack { Text("field") }.onExitCommand { counter.count += 1 })
        XCTAssertTrue(press(VK_ESCAPE, in: root))
        XCTAssertEqual(counter.count, 1)
        XCTAssertFalse(press(VK_RETURN, in: root), "only Escape")
        XCTAssertEqual(counter.count, 1)
    }

    func testGoneWithItsView() throws {
        let counter = Counter()
        let root = try renderInWindow(Text("field").onExitCommand { counter.count += 1 })
        DestroyWindow(root)
        XCTAssertFalse(press(VK_ESCAPE, in: testWindow))
        XCTAssertEqual(counter.count, 0)
    }

    func testInnermostWins() throws {
        var ran: [String] = []
        let root = try renderInWindow(VStack {
            Text("inner").onExitCommand { ran.append("inner") }
        }.onExitCommand { ran.append("outer") })
        XCTAssertTrue(press(VK_ESCAPE, in: root))
        XCTAssertEqual(ran, ["inner"])
    }

    /// On a button with its own shortcut, both work and both go with it.
    func testKeepsAButtonsShortcut() throws {
        var ran: [String] = []
        let root = try renderInWindow(
            Button("Save") { ran.append("save") }
                .keyboardShortcut("s", modifiers: [])
                .onExitCommand { ran.append("exit") })
        XCTAssertTrue(press(Int32(UInt8(ascii: "S")), in: root))
        XCTAssertTrue(press(VK_ESCAPE, in: root))
        XCTAssertEqual(ran, ["save", "exit"])
        DestroyWindow(root)
        XCTAssertFalse(press(Int32(UInt8(ascii: "S")), in: testWindow))
        XCTAssertFalse(press(VK_ESCAPE, in: testWindow))
    }
}
