import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIShadowTest".utf16) + [0]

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

private func descendants(of hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += descendants(of: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetWindowTextW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func screenRect(_ hwnd: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

// `.shadow(...)` on Win32: the shadow draws from a lifted layer, so the
// view keeps its size and its siblings don't move.
final class Win32ShadowTests: XCTestCase {
    override func tearDown() {
        if let w = testWindow {
            var child = GetWindow(w, UINT(GW_CHILD))
            while let c = child {
                let next = GetWindow(c, UINT(GW_HWNDNEXT))
                DestroyWindow(c)
                child = next
            }
        }
        super.tearDown()
    }

    private func siblingRects(shadow: Bool) throws -> (before: RECT, middle: RECT, after: RECT) {
        let middle = Text("middle")
        let stack = try XCTUnwrap(winRenderView(HStack(spacing: 4) {
            Text("before")
            if shadow { middle.shadow(color: .black, radius: 6, x: 4, y: 3) } else { middle }
            Text("after")
        }, in: testContext()))
        defer { DestroyWindow(stack) }
        func rect(_ text: String) throws -> RECT {
            screenRect(try XCTUnwrap(descendants(of: testWindow).first { windowText(of: $0) == text }, text))
        }
        return (try rect("before"), try rect("middle"), try rect("after"))
    }

    func testSiblingsAreWhereTheyAreWithoutTheShadow() throws {
        let plain = try siblingRects(shadow: false)
        let shadowed = try siblingRects(shadow: true)
        XCTAssertEqual(shadowed.before.left - plain.before.left, 0)
        XCTAssertEqual(shadowed.after.left - shadowed.before.left, plain.after.left - plain.before.left,
                       "the shadow doesn't push the next sibling")
        XCTAssertEqual(shadowed.middle.left - shadowed.before.left, plain.middle.left - plain.before.left,
                       "the content stays in its slot")
        XCTAssertEqual(shadowed.middle.right - shadowed.middle.left, plain.middle.right - plain.middle.left,
                       "at its own size")
    }

    func testShadowDrawsPastTheSlotAndPassesClicksThrough() throws {
        let slot = try XCTUnwrap(winRenderView(Color.blue.frame(width: 80, height: 30)
            .shadow(color: .black, radius: 6, x: 4, y: 3), in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: slot), "the shadow is lifted")
        let container = try XCTUnwrap(layer.content)
        let reach = px(10, for: testWindow)  // radius 6 + max offset 4
        let s = screenRect(slot), drawn = screenRect(container)
        XCTAssertEqual(s.right - s.left, px(80, for: testWindow), "the slot is the content's size")
        XCTAssertEqual(drawn.left, s.left - reach)
        XCTAssertEqual(drawn.top, s.top - reach)
        XCTAssertEqual(drawn.right, s.right + reach)
        XCTAssertEqual(drawn.bottom, s.bottom + reach)
        let content = screenRect(try XCTUnwrap(GetWindow(container, UINT(GW_CHILD))))
        XCTAssertEqual(content.left, s.left, "the content sits over the slot")
        XCTAssertEqual(content.top, s.top)
        XCTAssertEqual(content.right, s.right)
        XCTAssertEqual(content.bottom, s.bottom)

        func hit(_ x: Int32, _ y: Int32) -> LRESULT {
            SendMessageW(container, UINT(WM_NCHITTEST), 0, LPARAM((Int(y) << 16) | (Int(x) & 0xFFFF)))
        }
        XCTAssertEqual(hit(drawn.right - 2, drawn.bottom - 2), LRESULT(HTTRANSPARENT), "the shadow")
        XCTAssertNotEqual(hit(s.left + 5, s.top + 5), LRESULT(HTTRANSPARENT), "the content")
    }
}
