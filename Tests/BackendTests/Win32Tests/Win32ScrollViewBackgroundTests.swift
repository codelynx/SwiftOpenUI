import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Issue #310: a `.background` behind a ScrollView fills the whole ScrollView,
// including the viewport below content shorter than the ScrollView, as in
// SwiftUI. The ScrollView's own erase used its class's window brush instead.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIScrollViewBackgroundTest".utf16) + [0]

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
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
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

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The color the window erases to at (x, y) of its client area, drawn into
/// an offscreen bitmap so the test doesn't depend on the window being shown.
private func erasedColor(of hwnd: HWND, x: Int32, y: Int32) -> COLORREF {
    var rect = RECT()
    GetClientRect(hwnd, &rect)
    let screen = GetDC(nil)
    let dc = CreateCompatibleDC(screen)
    let bitmap = CreateCompatibleBitmap(screen, rect.right, rect.bottom)
    let old = SelectObject(dc, bitmap)
    SendMessageW(hwnd, UINT(WM_ERASEBKGND), WPARAM(UInt(bitPattern: dc)), 0)
    let color = GetPixel(dc, x, y)
    SelectObject(dc, old)
    DeleteObject(bitmap)
    DeleteDC(dc)
    ReleaseDC(nil, screen)
    return color
}

final class Win32ScrollViewBackgroundTests: XCTestCase {

    /// Below a single short row, the ScrollView shows the background behind it.
    func testBackgroundFillsViewportBelowShortContent() throws {
        let view = ScrollView {
            Text("Row")
        }
        .frame(width: 120, height: 80)
        .background(Color(red: 0.0, green: 0.0, blue: 1.0))

        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        defer { DestroyWindow(root) }
        SetWindowPos(root, nil, 0, 0, 120, 80, UINT(SWP_NOZORDER))
        pump()

        let scroll = try XCTUnwrap(([root] + descendants(of: root))
            .first { className(of: $0) == "SwiftUIScrollView" })
        var rect = RECT()
        GetClientRect(scroll, &rect)
        XCTAssertGreaterThan(rect.bottom, 40, "the ScrollView should be taller than its one row")

        let color = erasedColor(of: scroll, x: 2, y: rect.bottom - 2)
        XCTAssertEqual(win32_GetRValue(color), 0)
        XCTAssertEqual(win32_GetGValue(color), 0)
        XCTAssertEqual(win32_GetBValue(color), 255)
    }
}
