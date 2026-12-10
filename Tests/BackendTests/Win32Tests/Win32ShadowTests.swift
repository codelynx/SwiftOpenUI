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

    /// The content draws from a lifted layer at its own size; the shadow
    /// from a see-through halo just below it, 3 sigma plus the offset past
    /// the slot on every side. Clicks on the halo go to the views beneath.
    func testShadowDrawsInAHaloPastTheSlotAndPassesClicksThrough() throws {
        let slot = try XCTUnwrap(winRenderView(Color.blue.frame(width: 80, height: 30)
            .shadow(color: .black, radius: 6, x: 4, y: 3), in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: slot), "the content is lifted")
        let halo = try XCTUnwrap(layer.halo?.hwnd, "with a halo")
        let reach = px(22, for: testWindow)  // 3 sigma of radius 6 + max offset 4
        let s = screenRect(slot), drawn = screenRect(halo), lifted = screenRect(layer.lifted)
        XCTAssertEqual(s.right - s.left, px(80, for: testWindow), "the slot is the content's size")
        XCTAssertEqual(lifted.left, s.left, "the content sits over the slot")
        XCTAssertEqual(lifted.right, s.right)
        XCTAssertEqual(drawn.left, s.left - reach)
        XCTAssertEqual(drawn.top, s.top - reach)
        XCTAssertEqual(drawn.right, s.right + reach)
        XCTAssertEqual(drawn.bottom, s.bottom + reach)
        XCTAssertNotEqual(win32_GetWindowLongPtrW(halo, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED), 0, "see-through")
        XCTAssertEqual(GetWindow(layer.lifted, UINT(GW_HWNDNEXT)), halo, "just below the content")
        XCTAssertEqual(SendMessageW(halo, UINT(WM_NCHITTEST), 0, 0), LRESULT(HTTRANSPARENT), "clicks pass through")
    }

    /// Paints a shadow into a bitmap: the content's rectangle, moved by the
    /// offset, in the shadow's color, blurred so it fades evenly on every side.
    private func paintedShadow(_ info: ShadowInfo, width: Int, height: Int) -> [UInt32] {
        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        let memory = CreateCompatibleDC(screen)!
        defer { DeleteDC(memory) }
        var bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        bmi.bmiHeader.biWidth = LONG(width)
        bmi.bmiHeader.biHeight = -LONG(height)
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        bmi.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        let dib = CreateDIBSection(memory, &bmi, UINT(DIB_RGB_COLORS), &bits, nil, 0)!
        defer { DeleteObject(dib) }
        let old = SelectObject(memory, dib)
        defer { SelectObject(memory, old) }
        win32PaintShadow(memory, size: (width, height), info: info, background: (1, 1, 1))
        GdiFlush()
        let p = bits!.bindMemory(to: UInt32.self, capacity: width * height)
        return Array(UnsafeBufferPointer(start: p, count: width * height))
    }

    func testShadowIsSoftInItsColorAndEvenOnEverySide() throws {
        func gray(_ p: UInt32) -> Int { Int(p & 0xFF) }
        let width = 80, height = 60
        // A black, radius 3 shadow around a centered box, no offset.
        let even = ShadowInfo(color: .black, radius: 3, x: 0, y: 0)
        even.inset = 20
        let pixels = paintedShadow(even, width: width, height: height)
        func at(_ x: Int, _ y: Int) -> Int { gray(pixels[y * width + x]) }
        XCTAssertLessThan(at(40, 30), 20, "black under the content, not gray")
        XCTAssertEqual(at(0, 0), 255, "the background far away")
        XCTAssertEqual(at(18, 30), at(61, 30), accuracy: 2, "as much on the left as on the right")
        XCTAssertEqual(at(40, 18), at(40, 41), accuracy: 2, "as much above as below")
        XCTAssertGreaterThan(at(18, 30), at(20, 30), "fading out")
        XCTAssertGreaterThan(at(14, 30), at(18, 30))
        XCTAssertLessThan(at(18, 30), 240, "visible past the edge")
        XCTAssertGreaterThan(at(18, 30), 20)

        // Moved by the offset: more to the right and below.
        let moved = ShadowInfo(color: .black, radius: 3, x: 4, y: 4)
        moved.inset = 20
        let shifted = paintedShadow(moved, width: width, height: height)
        XCTAssertLessThan(gray(shifted[30 * width + 62]), gray(shifted[30 * width + 17]))
    }

    /// The halo's pixels are premultiplied, opaque in the shadow's color
    /// under the content and see-through far from it, so the views beside
    /// the shadow show through it.
    func testHaloPixelsFadeToSeeThrough() throws {
        let width = 40, height = 20, reach = 12
        let pixels = win32ShadowHaloPixels(width: width, height: height, reach: reach, color: (0, 0, 0, 1),
                                           radius: 3, offsetX: 0, offsetY: 0)
        let full = width + 2 * reach
        XCTAssertEqual(pixels.count, full * (height + 2 * reach))
        func alpha(_ x: Int, _ y: Int) -> Int { Int(pixels[y * full + x] >> 24) }
        XCTAssertEqual(alpha(full / 2, reach + height / 2), 255, "under the content")
        XCTAssertEqual(alpha(0, 0), 0, "see-through far away")
        XCTAssertGreaterThan(alpha(reach - 2, reach + height / 2), 20, "a soft edge past the content")
        XCTAssertLessThan(alpha(reach - 2, reach + height / 2), 230)
        XCTAssertEqual(alpha(reach - 2, reach + height / 2), alpha(full - reach + 1, reach + height / 2), accuracy: 2,
                       "as much on the left as on the right")
        let gray = win32ShadowHaloPixels(width: width, height: height, reach: reach, color: (0.5, 0.5, 0.5, 0.5),
                                         radius: 3, offsetX: 0, offsetY: 0)[(reach + height / 2) * full + full / 2]
        XCTAssertEqual(Int(gray >> 24), 128, "the color's alpha")
        XCTAssertEqual(Int(gray & 0xFF), 64, "premultiplied")
    }
}
