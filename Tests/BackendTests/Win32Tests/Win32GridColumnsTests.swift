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

/// A frame's horizontal center, doubled to stay in whole pixels.
private func center2(_ r: RECT) -> Int32 { r.left + r.right }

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
        // Cells of one column line up: centered in it, as in SwiftUI (#266).
        XCTAssertEqual(center2(z), center2(longer), accuracy: 2)
        XCTAssertGreaterThan(z.left, longer.left, "z stretched to its column")
    }

    /// Left out, the spacing is SwiftUI's default 8 pt, not 0.
    func testBareGridUsesDefaultSpacing() throws {
        let root = try XCTUnwrap(winRenderView(Grid {
            GridRow { Text("x"); Text("longer label") }
        }, in: testContext()))
        let x = try frame(of: "x", in: root)
        let longer = try frame(of: "longer label", in: root)
        // One GridRow is one row: its cells sit side by side.
        XCTAssertEqual(longer.top, x.top)
        XCTAssertEqual(longer.left - x.right, px(8, for: testWindow))
    }

    /// Auto-wrap `Grid(columns:)`: columns line up across rows, each as wide
    /// as its widest cell (core's computeGridLayout). Each row used to be
    /// laid out on its own.
    func testAutoWrapColumnsLineUpAcrossRows() throws {
        let root = try XCTUnwrap(winRenderView(Grid(columns: 2, spacing: 4) {
            Text("a"); Text("much longer text")
            Text("long text here"); Text("b")
        }, in: testContext()))
        let a = try frame(of: "a", in: root)
        let longText = try frame(of: "long text here", in: root)
        let muchLonger = try frame(of: "much longer text", in: root)
        let b = try frame(of: "b", in: root)
        XCTAssertEqual(center2(a), center2(longText), accuracy: 2)
        XCTAssertEqual(center2(b), center2(muchLonger), accuracy: 2, "second column doesn't line up")
        XCTAssertGreaterThanOrEqual(muchLonger.left, longText.right, "columns overlap")
    }

    /// A spanning cell wider than its columns widens them (core's
    /// computeExplicitGridLayout, #250) instead of being cut to their width.
    func testWideSpanWidensItsColumns() throws {
        let label = "a much wider spanning cell"
        let natural = try XCTUnwrap(winRenderView(Text(label), in: testContext()))
        var n = RECT()
        GetWindowRect(natural, &n)
        DestroyWindow(natural)

        let root = try XCTUnwrap(winRenderView(Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { Text("a"); Text("b") }
            GridRow { Text(label).gridCellColumns(2) }
        }, in: testContext()))
        let a = try frame(of: "a", in: root)
        let b = try frame(of: "b", in: root)
        let wide = try frame(of: label, in: root)
        XCTAssertGreaterThanOrEqual(wide.right - wide.left, n.right - n.left, "span cut to its columns")
        // The two columns share the span equally: a and b sit centered in
        // its halves (minus the 4 px spacing between them).
        let column = (wide.right - wide.left - px(4, for: testWindow)) / 2
        XCTAssertEqual(center2(a), 2 * wide.left + column, accuracy: 2, "column 0 not widened equally")
        XCTAssertEqual(center2(b), 2 * wide.right - column, accuracy: 2, "column 1 not widened equally")
    }

    /// A child of an explicit-row grid that isn't a GridRow spans every
    /// column, as in SwiftUI. It's one cell, even if it has children.
    func testNonGridRowChildSpansEveryColumn() throws {
        let root = try XCTUnwrap(winRenderView(Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { Text("a"); Text("longer label") }
            HStack(spacing: 0) { Text("p"); Text("q") }
            GridRow { Text("b"); Text("c") }
        }, in: testContext()))
        let a = try frame(of: "a", in: root)
        let longer = try frame(of: "longer label", in: root)
        let p = try frame(of: "p", in: root)
        let q = try frame(of: "q", in: root)
        let b = try frame(of: "b", in: root)
        XCTAssertEqual(q.top, p.top, "the HStack was split into cells")
        XCTAssertEqual(q.left, p.right, "the HStack was split into cells")
        XCTAssertGreaterThan(p.top, a.top)
        XCTAssertGreaterThan(b.top, p.top)
        // The row's cell spans every column: the HStack, at its own width,
        // is centered across the whole grid (#266), not in column 0.
        let pHwnd = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == "p" })
        let hstack = try XCTUnwrap(GetParent(pHwnd))
        var r = RECT()
        GetWindowRect(hstack, &r)
        XCTAssertEqual(center2(r), a.left + longer.right, accuracy: 2, "the row isn't centered across the grid")
    }

    // MARK: A GridRow outside a Grid acts like a Group (#261)

    func testGridRowInVStackStacksItsCells() throws {
        let root = try XCTUnwrap(winRenderView(VStack(spacing: 4) {
            Text("top")
            GridRow { Text("a"); Text("b") }
        }, in: testContext()))
        let top = try frame(of: "top", in: root)
        let a = try frame(of: "a", in: root)
        let b = try frame(of: "b", in: root)
        XCTAssertGreaterThan(a.top, top.top)
        XCTAssertGreaterThan(b.top, a.top, "the GridRow's cells sit side by side")
    }

    func testGridRowInHStackSitsInTheRow() throws {
        let root = try XCTUnwrap(winRenderView(HStack(spacing: 12) {
            Text("x")
            GridRow { Text("a"); Text("b") }
        }, in: testContext()))
        let x = try frame(of: "x", in: root)
        let a = try frame(of: "a", in: root)
        let b = try frame(of: "b", in: root)
        XCTAssertGreaterThanOrEqual(a.left, x.right)
        XCTAssertGreaterThanOrEqual(b.left, a.right)
        // The HStack's spacing applies between the cells: they're its children.
        XCTAssertEqual(b.left - a.right, a.left - x.right)
    }

    func testGridRowOnItsOwnIsAGroup() throws {
        let root = try XCTUnwrap(winRenderView(GridRow { Text("a"); Text("b") }, in: testContext()))
        let a = try frame(of: "a", in: root)
        let b = try frame(of: "b", in: root)
        XCTAssertGreaterThan(b.top, a.top)
        XCTAssertEqual(b.left, a.left)
    }
}
