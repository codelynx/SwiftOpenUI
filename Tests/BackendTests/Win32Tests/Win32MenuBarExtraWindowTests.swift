import XCTest
import SwiftOpenUI
@testable import BackendWin32
import WinSDK

final class Win32MenuBarExtraWindowTests: XCTestCase {
    func testWindowOpensByThePointerInsideTheWorkArea() {
        let work = RECT(left: 60, top: 0, right: 1920, bottom: 1040)
        func place(_ x: LONG, _ y: LONG, _ width: LONG, _ height: LONG) -> [LONG] {
            let frame = win32Frame(nextTo: POINT(x: x, y: y), width: width, height: height, in: work)
            return [frame.left, frame.top, frame.right, frame.bottom]
        }

        XCTAssertEqual(place(1800, 1060, 400, 600), [1520, 440, 1920, 1040])
        XCTAssertEqual(place(30, 500, 400, 200), [60, 400, 460, 600])
        XCTAssertEqual(place(900, 1060, 3000, 2000), [60, 0, 1920, 1040])
    }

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
