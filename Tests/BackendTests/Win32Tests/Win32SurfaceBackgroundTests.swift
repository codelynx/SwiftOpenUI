import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUISurfaceBgTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, surfaceBgTestProc, 108, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let surfaceBgTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func classOf(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The color of the brush `parent` gives `child` for WM_CTLCOLORSTATIC.
private func ctlColor(of parent: HWND, for child: HWND) -> COLORREF? {
    let hdc = GetDC(child)
    defer { ReleaseDC(child, hdc) }
    let result = SendMessageW(parent, UINT(WM_CTLCOLORSTATIC),
                              WPARAM(UInt(bitPattern: hdc)), LPARAM(Int(bitPattern: child)))
    guard let brush = HBRUSH(bitPattern: Int(result)) else { return nil }
    var logBrush = LOGBRUSH()
    GetObjectW(brush, Int32(MemoryLayout<LOGBRUSH>.size), &logBrush)
    return logBrush.lbColor
}

private let yellow = Color(red: 1, green: 1, blue: 0)
private let yellowRef: COLORREF = 0x0000FFFF  // 0x00BBGGRR

// Text moved by `.offset` and Direct2D surfaces (`.opacity`, `.scaleEffect`,
// `.blur`) show the background behind them, not a gray or white box.
final class Win32SurfaceBackgroundTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testOffsetTextGetsTheBackgroundBehindIt() throws {
        _ = try XCTUnwrap(winRenderView(VStack {
            Text("moved").offset(x: 10, y: 5)
        }.background(yellow), in: testContext()))
        // The moved text draws from a lifted window in the root, which asks
        // the slot's parent chain for its colors.
        let text = try XCTUnwrap(descendants(of: testWindow).first { windowText(of: $0) == "moved" })
        let lifted = try XCTUnwrap(GetParent(text))
        XCTAssertEqual(ctlColor(of: lifted, for: text), yellowRef, "not the default gray")
    }

    func testSurfaceResolvesTheBackgroundBehindIt() throws {
        _ = try XCTUnwrap(winRenderView(VStack {
            Text("faded").opacity(0.5)
            Text("soft").blur(radius: 2)
        }.background(yellow), in: testContext()))
        // The blurred one is in a lifted window at the root; it still takes
        // the background behind its slot.
        let surfaces = descendants(of: testWindow).filter { classOf($0) == "SwiftUID2DSurface" }
        XCTAssertEqual(surfaces.count, 2)
        for surface in surfaces {
            let color = inheritedBackgroundColor(for: surface)
            XCTAssertEqual(color.r, 1); XCTAssertEqual(color.g, 1); XCTAssertEqual(color.b, 0)
        }
    }
}
