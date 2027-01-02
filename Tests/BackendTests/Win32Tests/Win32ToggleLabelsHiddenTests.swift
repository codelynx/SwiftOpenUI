import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

final class Win32ToggleLabelsHiddenTests: XCTestCase {
    func testHiddenLabelIsNotDrawn() throws {
        let instance = GetModuleHandleW(nil)!
        let root = "STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 400, 300, nil, nil, instance, nil)
        }!
        defer { DestroyWindow(root) }
        let context = RenderContext(parent: root, hInstance: instance)

        for style in [ToggleStyleType.checkbox, .switch] {
            let shown = try XCTUnwrap(winRenderView(
                Toggle("Game mode", isOn: .constant(true)).toggleStyle(style), in: context))
            let hidden = try XCTUnwrap(winRenderView(
                Toggle("Game mode", isOn: .constant(true)).toggleStyle(style).labelsHidden(), in: context))

            XCTAssertEqual(text(of: shown), "Game mode", "\(style)")
            XCTAssertEqual(text(of: hidden), "", "\(style)")
            XCTAssertEqual(win32AccessibleName(hidden), "Game mode", "\(style)")
        }
    }

    private func text(of window: HWND) -> String {
        var buffer = [WCHAR](repeating: 0, count: 64)
        GetWindowTextW(window, &buffer, Int32(buffer.count))
        return String(decodingCString: buffer, as: UTF16.self)
    }
}
