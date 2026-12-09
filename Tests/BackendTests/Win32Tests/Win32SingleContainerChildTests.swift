import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #311: `VStack { HStack { a; b } }` lays out the HStack, so `a` and `b` sit
// side by side, as in SwiftUI; the HStack used to dissolve into the VStack.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUISingleContainerChildTest".utf16) + [0]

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

final class Win32SingleContainerChildTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
        return root
    }

    private func frame(_ text: String, in root: HWND) throws -> RECT {
        let hwnd = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == text }, "no \"\(text)\"")
        var r = RECT()
        GetWindowRect(hwnd, &r)
        return r
    }

    func testHStackInAVStackIsSideBySide() throws {
        let root = try show(VStack(spacing: 0) { HStack { Text("a1"); Text("b1") } })
        let a = try frame("a1", in: root), b = try frame("b1", in: root)
        XCTAssertEqual(a.top, b.top, "a1 and b1 aren't in one row")
        XCTAssertGreaterThanOrEqual(b.left, a.right, "b1 isn't beside a1")
    }

    func testVStackInAnHStackIsStacked() throws {
        let root = try show(HStack { VStack(spacing: 0) { Text("a2"); Text("b2") } })
        let a = try frame("a2", in: root), b = try frame("b2", in: root)
        XCTAssertGreaterThanOrEqual(b.top, a.bottom, "b2 isn't below a2")
        XCTAssertEqual(a.left, b.left)
    }

    func testHStackInAGroupInAVStackIsSideBySide() throws {
        let root = try show(VStack { Group { HStack { Text("a3"); Text("b3") } } })
        let a = try frame("a3", in: root), b = try frame("b3", in: root)
        XCTAssertEqual(a.top, b.top)
    }

    /// List content still splices into the stack.
    func testGroupOfTextsInAnHStackIsSideBySide() throws {
        let root = try show(HStack { Group { Text("a4"); Text("b4") } })
        let a = try frame("a4", in: root), b = try frame("b4", in: root)
        XCTAssertEqual(a.top, b.top)
        XCTAssertGreaterThanOrEqual(b.left, a.right)
    }
}
