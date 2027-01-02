import XCTest
import SwiftOpenUI
@testable import BackendWin32
import WinSDK

final class Win32MenuBarExtraWindowTests: XCTestCase {
    func testWindowTakesTheSizeOfItsContent() throws {
        let scene = MenuBarExtra("Tray", systemImage: "star") {
            Text("content").frame(width: 392, height: 500)
        }
        .menuBarExtraStyle(.window)
        .window(scenePath: "fits")
        scene.win32CreateWindow(hInstance: GetModuleHandleW(nil), environment: EnvironmentValues())

        let window = try XCTUnwrap(Win32WindowRegistry.shared.liveWindow(id: scene.id))
        defer { DestroyWindow(window) }
        var client = RECT()
        GetClientRect(window, &client)
        XCTAssertEqual(client.right, px(392, for: window))
        XCTAssertEqual(client.bottom, px(500, for: window))
    }
}
