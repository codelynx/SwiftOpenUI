import XCTest
import SwiftOpenUI
@testable import BackendWin32
import WinSDK

final class Win32CustomLabelButtonChromeTests: XCTestCase {
    func testDefaultStyleKeepsPaddingAroundAViewLabel() throws {
        let window = try XCTUnwrap("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, GetModuleHandleW(nil), nil)
        })
        defer { DestroyWindow(window) }
        let context = RenderContext(parent: window, hInstance: GetModuleHandleW(nil))

        func width(_ view: some View) throws -> Int32 {
            let hwnd = try XCTUnwrap(winRenderView(view, in: context))
            var rect = RECT()
            GetWindowRect(hwnd, &rect)
            return rect.right - rect.left
        }

        let label = try width(Text("Restart").frame(width: 100))
        XCTAssertGreaterThan(try width(Button(action: {}) { Text("Restart").frame(width: 100) }), label)
        XCTAssertEqual(
            try width(Button(action: {}) { Text("Restart").frame(width: 100) }.buttonStyle(.plain)), label)
    }
}
