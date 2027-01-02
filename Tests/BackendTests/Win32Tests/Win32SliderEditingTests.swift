import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

final class Win32SliderEditingTests: XCTestCase {
    func testADragThatLosesTheCaptureStillEnds() throws {
        let instance = GetModuleHandleW(nil)!
        let root = "STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 400, 300, nil, nil, instance, nil)
        }!
        defer { DestroyWindow(root) }

        var events: [Bool] = []
        let slider = try XCTUnwrap(winRenderView(
            Slider(value: .constant(0), in: 0...1) { events.append($0) },
            in: RenderContext(parent: root, hInstance: instance)))

        SendMessageW(slider, UINT(WM_LBUTTONDOWN), 0, LPARAM(100))
        SendMessageW(slider, UINT(WM_CAPTURECHANGED), 0, 0)
        SendMessageW(slider, UINT(WM_LBUTTONUP), 0, LPARAM(100))

        XCTAssertEqual(events, [true, false])
    }

    func testADragReportsItsStartAndItsEndAfterTheValue() throws {
        let instance = GetModuleHandleW(nil)!
        let root = "STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 400, 300, nil, nil, instance, nil)
        }!
        defer { DestroyWindow(root) }

        var value = 0.0
        var events: [String] = []
        let binding = Binding(get: { value }, set: { value = $0; events.append("value") })
        let slider = try XCTUnwrap(winRenderView(
            Slider(value: binding, in: 0...1) { events.append($0 ? "start" : "end") },
            in: RenderContext(parent: root, hInstance: instance)))

        SendMessageW(slider, UINT(WM_LBUTTONDOWN), 0, LPARAM(100))
        SendMessageW(slider, UINT(WM_LBUTTONUP), 0, LPARAM(100))

        XCTAssertEqual(events, ["start", "value", "end"])
        XCTAssertGreaterThan(value, 0)
    }
}
