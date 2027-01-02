import XCTest
import SwiftOpenUI
@testable import BackendWin32
import WinSDK

final class Win32ControlSizeTests: XCTestCase {
    func testASmallButtonStaysSmallAfterAFontAndATitleChange() throws {
        let window = try XCTUnwrap("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, GetModuleHandleW(nil), nil)
        })
        defer { DestroyWindow(window) }
        let context = RenderContext(parent: window, hInstance: GetModuleHandleW(nil))

        func width(_ hwnd: HWND) -> Int32 {
            var rect = RECT()
            GetWindowRect(hwnd, &rect)
            return rect.right - rect.left
        }

        let button = Button("Disconnect") {}
        let regular = try XCTUnwrap(winRenderView(button.font(.body), in: context))
        let small = try XCTUnwrap(winRenderView(button.controlSize(.small).font(.body), in: context))
        XCTAssertLessThan(width(small), width(regular))

        XCTAssertTrue(winRefreshButton(regular, title: "Connect now", action: {}))
        XCTAssertTrue(winRefreshButton(small, title: "Connect now", action: {}))
        XCTAssertLessThan(width(small), width(regular))
    }
}
