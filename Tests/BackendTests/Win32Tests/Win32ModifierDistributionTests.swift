import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #5: a modifier on list content applies to each element on Win32, as in
// SwiftUI: `ForEach(1..<5) { Text } .border(.red)` draws four borders.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIModifierDistributionTest".utf16) + [0]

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

/// The border containers in `root`'s tree.
private func borders(in root: HWND) -> [HWND] {
    ([root] + descendants(of: root)).filter { hostedNodeKind(of: $0) == .border }
}

/// The window showing `text` in `root`'s tree.
private func window(showing text: String, in root: HWND) -> HWND? {
    descendants(of: root).first { windowText(of: $0) == text }
}

/// The border container around `hwnd`, if any.
private func enclosingBorder(of hwnd: HWND) -> HWND? {
    var current = GetParent(hwnd)
    while let c = current, c != testWindow {
        if hostedNodeKind(of: c) == .border { return c }
        current = GetParent(c)
    }
    return nil
}

private func width(of hwnd: HWND) -> Int32 {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r.right - r.left
}

final class Win32ModifierDistributionTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// Each row of `rows` sits in its own border.
    private func assertOneBorderPerRow(_ root: HWND, rows: [String], line: UInt = #line) {
        XCTAssertEqual(borders(in: root).count, rows.count, "border count", line: line)
        let enclosing = rows.compactMap { window(showing: $0, in: root).flatMap(enclosingBorder(of:)) }
        XCTAssertEqual(enclosing.count, rows.count, "a row without a border", line: line)
        XCTAssertEqual(Set(enclosing).count, rows.count, "rows share a border", line: line)
    }

    private let rows = ["Child 1", "Child 2", "Child 3", "Child 4"]

    /// The issue's snippet.
    func testBorderedForEachInVStack() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        }, in: testContext()))
        assertOneBorderPerRow(root, rows: rows)
    }

    func testBorderedForEachAmongStatements() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("head")
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        }, in: testContext()))
        assertOneBorderPerRow(root, rows: rows)
        XCTAssertNil(window(showing: "head", in: root).flatMap(enclosingBorder(of:)))
    }

    func testBorderedForEachInHStack() throws {
        let root = try XCTUnwrap(winRenderView(HStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        }, in: testContext()))
        assertOneBorderPerRow(root, rows: rows)
    }

    func testBorderedGroupInVStack() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Group {
                Text("Child 1")
                Text("Child 2")
            }.border(Color.red)
        }, in: testContext()))
        assertOneBorderPerRow(root, rows: ["Child 1", "Child 2"])
    }

    func testBorderedForEachInList() throws {
        let root = try XCTUnwrap(winRenderView(List {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        }, in: testContext()))
        assertOneBorderPerRow(root, rows: rows)
    }

    /// Rendered on its own, not as a container's child.
    func testBorderedForEachAtRoot() throws {
        let root = try XCTUnwrap(winRenderView(
            ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red),
            in: testContext()))
        assertOneBorderPerRow(root, rows: rows)
    }

    /// Nested modifiers wrap each element: the frame gives each row its width.
    func testFramedAndBorderedRows() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            ForEach(1..<3) { i in Text("Child \(i)") }
                .frame(width: 120)
                .border(Color.red)
        }, in: testContext()))
        assertOneBorderPerRow(root, rows: ["Child 1", "Child 2"])
        for b in borders(in: root) {
            XCTAssertEqual(width(of: b), px(120, for: testWindow) + 2 * max(1, px(1, for: testWindow)))
        }
    }

    /// A modifier over one view is unchanged.
    func testBorderedSingleView() throws {
        let root = try XCTUnwrap(winRenderView(VStack { Text("only").border(Color.red) }, in: testContext()))
        XCTAssertEqual(borders(in: root).count, 1)
    }

    /// The descriptor describes the elements, as the render does.
    func testDescriptorMatchesRender() {
        let node = winDescribeView(VStack {
            ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red)
        })
        XCTAssertEqual(node.children.count, 4)
        XCTAssertTrue(node.children.allSatisfy { $0.typeName.hasPrefix("BorderView") })
        let rootNode = winDescribeView(ForEach(1..<5) { i in Text("Child \(i)") }.border(Color.red))
        XCTAssertEqual(rootNode.children.count, 4)
    }
}
