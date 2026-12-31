import XCTest
import WinSDK
import SwiftOpenUI
@testable import BackendWin32

final class Win32StatusItemTests: XCTestCase {
    private func click(_ title: String) {
        let item = "SwiftOpenUIStatusItem".withCString(encodedAs: UTF16.self) { className in
            title.withCString(encodedAs: UTF16.self) { FindWindowW(className, $0) }
        }
        SendMessageW(item, UINT(WM_APP) + 3, 0, LPARAM(WM_LBUTTONUP))
    }

    func testWindowStyleTogglesAndKeepsTheWindow() throws {
        let extra = MenuBarExtra("Status item test", image: "missing") { Text("Hello") }
            .menuBarExtraStyle(.window)
        extra.win32Render(hInstance: GetModuleHandleW(nil)!)
        let registry = Win32WindowRegistry.shared
        XCTAssertNil(registry.liveWindow(id: extra.window(scenePath: "0").id))
        XCTAssertFalse(registry.hasNoLiveWindows)

        click(extra.title)
        let window = try XCTUnwrap(registry.liveWindow(id: extra.window(scenePath: "0").id))
        defer { DestroyWindow(window) }
        XCTAssertTrue(IsWindowVisible(window))

        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        XCTAssertTrue(IsWindow(window))
        XCTAssertFalse(IsWindowVisible(window))

        click(extra.title)
        XCTAssertTrue(IsWindowVisible(window))
        click(extra.title)
        XCTAssertFalse(IsWindowVisible(window))
    }
}
