import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// SwiftUI's bare `Grid { GridRow … }` (no longer ambiguous) sizes each column
// by its widest cell on Win32, not every column by the widest cell.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIGridColumnsTest".utf16) + [0]

private func testContext() -> RenderContext {
    if testWindow == nil {
        testHInstance = GetModuleHandleW(nil)!
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = testHInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, testHInstance, nil)
        }
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result.append(contentsOf: descendants(of: c))
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func frame(of text: String, in root: HWND) throws -> RECT {
    let hwnd = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == text }, "no \(text)")
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

final class Win32GridColumnsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    func testBareGridSizesEachColumnByItsWidestCell() throws {
        let root = try XCTUnwrap(winRenderView(Grid {
            GridRow { Text("x"); Text("longer label") }
            GridRow { Text("y"); Text("z") }
        }, in: testContext()))
        let x = try frame(of: "x", in: root)
        let longer = try frame(of: "longer label", in: root)
        let z = try frame(of: "z", in: root)
        // The second column starts right after a narrow first column.
        XCTAssertLessThan(longer.left - x.left, longer.right - longer.left,
                          "first column as wide as the widest cell")
        // Cells of one column line up.
        XCTAssertEqual(z.left, longer.left)
    }
}
