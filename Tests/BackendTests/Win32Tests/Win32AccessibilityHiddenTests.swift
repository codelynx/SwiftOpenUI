import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

final class Win32AccessibilityHiddenTests: XCTestCase {
    func testHiddenViewIsMarkedForScreenReaders() throws {
        let instance = GetModuleHandleW(nil)!
        let root = "STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 400, 300, nil, nil, instance, nil)
        }!
        defer { DestroyWindow(root) }
        let context = RenderContext(parent: root, hInstance: instance)

        let shown = try XCTUnwrap(winRenderView(Text("a").accessibilityHidden(false), in: context))
        let hidden = try XCTUnwrap(winRenderView(Text("a").accessibilityHidden(true), in: context))

        XCTAssertEqual(win32_IsAccessibleInvisible(shown), 0)
        XCTAssertNotEqual(win32_IsAccessibleInvisible(hidden), 0)
    }
}
