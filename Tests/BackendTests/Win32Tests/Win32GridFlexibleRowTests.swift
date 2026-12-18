import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #266: in SwiftUI, a full-width Grid row that is flexible (a Divider, a
// Color with only a height) makes the grid take the width offered, and the
// extra is split equally across the columns; cells stay centered in them
// (measured in report 90).

private var testWindow: HWND!
private let testClassName: [WCHAR] = Array("SwiftUIGridFlexibleRowTest".utf16) + [0]

private func testContext() -> RenderContext {
    let hInstance = GetModuleHandleW(nil)!
    if testWindow == nil {
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = hInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, hInstance, nil)
        }
    }
    return RenderContext(parent: testWindow, hInstance: hInstance)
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

private func frame(_ hwnd: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

private func window(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == text }, "no \(text)")
}

private func width(_ r: RECT) -> Int32 { r.right - r.left }

/// The Grid: the first window under `root` (a VStack) that holds "a".
private func gridWindow(in root: HWND) throws -> HWND {
    let a = try window("a", in: root)
    var w = try XCTUnwrap(GetParent(a))
    while let parent = GetParent(w), parent != root { w = parent }
    return w
}

private func naturalWidth(_ text: String) throws -> Int32 {
    let hwnd = try XCTUnwrap(winRenderView(Text(text), in: testContext()))
    defer { DestroyWindow(hwnd) }
    return width(frame(hwnd))
}

final class Win32GridFlexibleRowTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    private func show(_ view: some View, width: Int32 = 500) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(VStack { view; Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, width, 300, UINT(SWP_NOZORDER))
        return root
    }

    /// The columns' widths from where their cells are centered: column 0
    /// holds "a", column 1 "longer label", 8 px apart.
    private func columnWidths(in root: HWND, grid: RECT) throws -> (Int32, Int32) {
        let a = frame(try window("a", in: root))
        let col0 = a.left + a.right - 2 * grid.left
        return (col0, width(grid) - px(8, for: testWindow) - col0)
    }

    private func assertWidensEqually(_ root: HWND, offered: Int32,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let grid = frame(try gridWindow(in: root))
        XCTAssertEqual(width(grid), offered, "the grid doesn't take the width offered", file: file, line: line)
        let (col0, col1) = try columnWidths(in: root, grid: grid)
        let natural0 = max(try naturalWidth("a"), try naturalWidth("b"))
        let natural1 = max(try naturalWidth("longer label"), try naturalWidth("c"))
        XCTAssertEqual(col0 - natural0, col1 - natural1, accuracy: 2,
                       "the extra isn't split equally", file: file, line: line)
        // Cells keep their own width, centered in their columns.
        let longer = frame(try window("longer label", in: root))
        let c = frame(try window("c", in: root))
        XCTAssertEqual(width(longer), try naturalWidth("longer label"), file: file, line: line)
        XCTAssertEqual(longer.left + longer.right, c.left + c.right, accuracy: 2, file: file, line: line)
    }

    /// Report 90 B1: a Divider row widens the grid to 500, the extra split
    /// equally, and the Divider spans the grid.
    func testDividerRowWidensTheGrid() throws {
        let root = try show(Grid {
            GridRow { Text("a"); Text("longer label") }
            Divider()
            GridRow { Text("b"); Text("c") }
        })
        try assertWidensEqually(root, offered: 500)
        let divider = try XCTUnwrap(descendants(of: root).first { isDividerHwnd($0) })
        XCTAssertEqual(frame(divider).left, frame(try gridWindow(in: root)).left)
        XCTAssertEqual(width(frame(divider)), 500)
    }

    /// B2, the control: with no flexible row the grid keeps its cells'
    /// width, centered.
    func testGridWithoutFlexibleRowKeepsItsWidth() throws {
        let root = try show(Grid {
            GridRow { Text("a"); Text("longer label") }
            GridRow { Text("b"); Text("c") }
        })
        let grid = frame(try gridWindow(in: root))
        let natural = max(try naturalWidth("a"), try naturalWidth("b")) + px(8, for: testWindow)
            + max(try naturalWidth("longer label"), try naturalWidth("c"))
        XCTAssertEqual(width(grid), natural)
        XCTAssertEqual(grid.left + grid.right, 2 * frame(root).left + 500, accuracy: 2, "not centered")
    }

    /// B3: a Color with only a height widens it the same way.
    func testColorRowWidensTheGrid() throws {
        let root = try show(Grid {
            GridRow { Text("a"); Text("longer label") }
            Color.red.frame(height: 4)
            GridRow { Text("b"); Text("c") }
        })
        try assertWidensEqually(root, offered: 500)
    }

    /// B5: beside a Text in an HStack, the grid takes what the Text leaves.
    func testDividerRowInHStackTakesTheRest() throws {
        let root = try show(HStack {
            Grid {
                GridRow { Text("a"); Text("longer label") }
                Divider()
                GridRow { Text("b"); Text("c") }
            }
            Text("side")
        })
        let side = frame(try window("side", in: root))
        let divider = frame(try XCTUnwrap(descendants(of: root).first { isDividerHwnd($0) }))
        XCTAssertEqual(divider.left, frame(root).left)
        XCTAssertEqual(side.left - divider.right, px(8, for: testWindow), "the grid doesn't fill up to the Text")
    }

    /// The grid follows the width it's offered when resized.
    func testWideningGridFollowsAResize() throws {
        let root = try show(Grid {
            GridRow { Text("a"); Text("longer label") }
            Divider()
            GridRow { Text("b"); Text("c") }
        })
        SetWindowPos(root, nil, 0, 0, 300, 300, UINT(SWP_NOZORDER | SWP_NOMOVE))
        try assertWidensEqually(root, offered: 300)
        SetWindowPos(root, nil, 0, 0, 640, 300, UINT(SWP_NOZORDER | SWP_NOMOVE))
        try assertWidensEqually(root, offered: 640)
    }
}
