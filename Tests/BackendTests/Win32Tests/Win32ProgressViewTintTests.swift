import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

final class Win32ProgressViewTintTests: XCTestCase {
    func testTintSetsTheBarColor() throws {
        let window = try XCTUnwrap(makeWindow())
        defer { DestroyWindow(window) }
        let context = RenderContext(parent: window, hInstance: GetModuleHandleW(nil)!)

        let bar = try XCTUnwrap(
            winRenderView(ProgressView(value: 0.5).tint(Color(red: 1, green: 0.5, blue: 0)), in: context))

        XCTAssertEqual(barColor(of: bar), win32_RGB(255, 127, 0))
    }

    func testAnUntintedBarKeepsTheDefaultColor() throws {
        let window = try XCTUnwrap(makeWindow())
        defer { DestroyWindow(window) }
        let context = RenderContext(parent: window, hInstance: GetModuleHandleW(nil)!)

        let bar = try XCTUnwrap(winRenderView(ProgressView(value: 0.5), in: context))

        XCTAssertEqual(barColor(of: bar), CLR_DEFAULT)
    }
}

private func barColor(of bar: HWND) -> COLORREF {
    COLORREF(SendMessageW(bar, UINT(PBM_SETBARCOLOR), 0, LPARAM(CLR_DEFAULT)))
}

private func makeWindow() -> HWND? {
    let name: [WCHAR] = Array("STATIC".utf16) + [0]
    return name.withUnsafeBufferPointer { pointer in
        CreateWindowExW(
            0, pointer.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
            0, 0, 400, 300, nil, nil, GetModuleHandleW(nil), nil)
    }
}
