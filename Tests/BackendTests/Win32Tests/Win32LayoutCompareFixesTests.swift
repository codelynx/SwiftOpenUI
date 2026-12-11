import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// Fixes from the Win32 / macOS / Web layout comparison
/// (ParityViewsContainers): a Slider fills its row, and a Stepper's label
/// shows the background around it.
final class Win32LayoutCompareFixesTests: XCTestCase {
    private var window: HWND!

    override func setUp() {
        super.setUp()
        window = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW),
                                 0, 0, 800, 600, nil, nil, GetModuleHandleW(nil)!, nil)
    }

    override func tearDown() {
        DestroyWindow(window)
        super.tearDown()
    }

    /// The root laid out at 600 × 400, as a window would.
    private func layOut<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(VStack(alignment: .leading, spacing: 0) { view; Spacer() },
                                               in: RenderContext(parent: window, hInstance: GetModuleHandleW(nil)!)))
        SetWindowPos(root, nil, 0, 0, 600, 400, UINT(SWP_NOZORDER))
        var msg = MSG()
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) { DispatchMessageW(&msg) }
        return root
    }

    private func width(_ hwnd: HWND) -> Int32 {
        var r = RECT()
        GetWindowRect(hwnd, &r)
        return r.right - r.left
    }

    /// `HStack { Slider; Text.frame(width: 32) }`: the slider takes the
    /// row's width less its sibling's, as in SwiftUI (it was a fixed 200).
    func testSliderFillsItsRow() throws {
        let root = try layOut(HStack {
            Slider(value: .constant(50), in: 0...100)
            Text("50").frame(width: 32)
        })
        let slider = try XCTUnwrap(descendants(of: root).first { winSliderValue($0) != nil })
        XCTAssertGreaterThan(width(slider), 500, "fills the 600 px row beside the 32 pt text")
    }

    /// The Stepper's label asks its container for its colors, and the
    /// container answers as the views around it do: here, a red
    /// background's brush, not the dialog gray.
    func testStepperLabelTakesTheBackgroundAroundIt() throws {
        let root = try layOut(Stepper("Count: 0", value: .constant(0), in: 0...3).background(Color.red))
        let label = try XCTUnwrap(descendants(of: root).first { className(of: $0) == "Static" && windowText(of: $0) == "Count: 0" })
        let container = try XCTUnwrap(GetParent(label))
        let outside = try XCTUnwrap(GetParent(container))
        let dc = GetDC(label)
        defer { ReleaseDC(label, dc) }
        let asked = SendMessageW(container, UINT(WM_CTLCOLORSTATIC), WPARAM(UInt(bitPattern: dc)), LPARAM(Int(bitPattern: label)))
        let around = SendMessageW(outside, UINT(WM_CTLCOLORSTATIC), WPARAM(UInt(bitPattern: dc)), LPARAM(Int(bitPattern: label)))
        XCTAssertNotEqual(around, 0)
        XCTAssertEqual(asked, around, "the label gets the brush of the views around the stepper")
    }
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += descendants(of: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetWindowTextW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}
