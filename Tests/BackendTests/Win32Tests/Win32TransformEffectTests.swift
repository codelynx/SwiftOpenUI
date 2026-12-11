import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITransformTest".utf16) + [0]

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

// `.scaleEffect` and `.rotationEffect` on Win32: content drawn with Direct2D
// keeps its unscaled size in layout and draws from a lifted layer centered
// over its slot, so it isn't clipped and doesn't move its siblings.
final class Win32TransformEffectTests: XCTestCase {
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

    private func size(_ r: RECT) -> (Int32, Int32) { (r.right - r.left, r.bottom - r.top) }

    /// The text's size drawn with Direct2D, unscaled. (A plain Text is a
    /// native control, which GDI measures slightly differently.)
    private func plainSize(_ text: String) throws -> (Int32, Int32) {
        let plain = try XCTUnwrap(winRenderView(Text(text).scaleEffect(1.0), in: testContext()))
        defer { DestroyWindow(plain) }
        return size(screenRect(plain))
    }

    /// The placeholder and what a lifted effect draws: its see-through
    /// halo with layered child windows, else the lifted surface.
    private func lifted(_ hwnd: HWND) throws -> (slot: RECT, drawn: RECT) {
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: hwnd), "the effect is lifted")
        let drawn = try layer.halo.map(\.hwnd) ?? XCTUnwrap(layer.content)
        return (screenRect(hwnd), screenRect(drawn))
    }

    func testScaleUpKeepsTheSlotAndDrawsPastIt() throws {
        let plain = try plainSize("1.5x")
        let hwnd = try XCTUnwrap(winRenderView(Text("1.5x").scaleEffect(1.5), in: testContext()))
        let (slot, drawn) = try lifted(hwnd)
        XCTAssertEqual(size(slot).0, plain.0, "the slot is the unscaled width")
        XCTAssertEqual(size(slot).1, plain.1, "the slot is the unscaled height")
        XCTAssertGreaterThanOrEqual(size(drawn).0, plain.0 * 3 / 2, "room for the scaled width")
        XCTAssertGreaterThanOrEqual(size(drawn).1, plain.1 * 3 / 2, "room for the scaled height")
        XCTAssertEqual(slot.left - drawn.left, drawn.right - slot.right, "centered horizontally")
        XCTAssertEqual(slot.top - drawn.top, drawn.bottom - slot.bottom, "centered vertically")
    }

    func testScaleDownKeepsTheSlot() throws {
        let plain = try plainSize("0.7x")
        let hwnd = try XCTUnwrap(winRenderView(Text("0.7x").scaleEffect(0.7), in: testContext()))
        let (slot, drawn) = try lifted(hwnd)
        XCTAssertEqual(size(slot).0, plain.0, "the slot is the unscaled width, as in SwiftUI")
        // (The halo keeps a pixel's margin.)
        XCTAssertLessThanOrEqual(size(drawn).0, plain.0 + 2, "nothing to draw past the slot")
    }

    func testScaledSiblingDoesNotMoveItsNeighbors() throws {
        func rects(scale: CGFloat) throws -> (Int32, Int32) {
            let stack = try XCTUnwrap(winRenderView(HStack(spacing: 20) {
                Text("left")
                Text("big").scaleEffect(scale)
                Text("right")
            }, in: testContext()))
            defer { DestroyWindow(stack) }
            func left(_ text: String) throws -> Int32 {
                screenRect(try XCTUnwrap(descendants(of: testWindow).first { windowText(of: $0) == text }, text)).left
            }
            return (try left("left"), try left("right"))
        }
        let plain = try rects(scale: 1.0)
        let scaled = try rects(scale: 1.5)
        XCTAssertEqual(scaled.1 - scaled.0, plain.1 - plain.0, "the scale doesn't push the next sibling")
    }

    func testRotationKeepsTheSlotAndCoversTheRotatedBounds() throws {
        let plain = try plainSize("Rotated")
        let hwnd = try XCTUnwrap(winRenderView(Text("Rotated").rotationEffect(.degrees(45)), in: testContext()))
        let (slot, drawn) = try lifted(hwnd)
        XCTAssertEqual(size(slot).0, plain.0, "the slot is the unrotated width")
        XCTAssertEqual(size(slot).1, plain.1, "the slot is the unrotated height")
        // A 45-degree turn's bounding box is (w + h) / sqrt(2) on each side.
        let side = Int32(Double(plain.0 + plain.1) / 2.0.squareRoot())
        XCTAssertGreaterThanOrEqual(size(drawn).0, side - 1)
        XCTAssertGreaterThanOrEqual(size(drawn).1, side - 1)
        XCTAssertEqual(slot.top - drawn.top, drawn.bottom - slot.bottom, "centered vertically")
    }

    /// The part of a scaled view past its slot is see-through, as in
    /// SwiftUI: an opaque lifted window covered the view below it with the
    /// background color (the "1.5x" label over "Button 1.3x").
    func testOverflowOfAScaledViewIsSeeThrough() throws {
        try XCTSkipUnless(win32LayeredChildrenSupported, "needs layered child windows")
        let hwnd = try XCTUnwrap(winRenderView(Text("1.5x").scaleEffect(1.5), in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: hwnd))
        let region = CreateRectRgn(0, 0, 0, 0)
        defer { DeleteObject(region) }
        XCTAssertEqual(GetWindowRgn(layer.lifted, region), NULLREGION, "the lifted window shows nothing itself")
        let halo = try XCTUnwrap(layer.halo)
        let (pixels, width) = halo.lastPushed
        XCTAssertGreaterThan(width, 0, "the scaled text is drawn in the halo")
        let height = pixels.count / width
        for (x, y) in [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)] {
            XCTAssertEqual(pixels[y * width + x] >> 24, 0, "corner (\(x), \(y)) is see-through")
        }
        XCTAssertTrue(pixels.contains { $0 >> 24 == 255 }, "the glyphs are drawn")
        XCTAssertGreaterThan(pixels.filter { $0 >> 24 == 0 }.count, pixels.count / 3,
                            "around the glyphs is see-through, not background")
        // Centered over the slot: as much drawn left of the middle as right.
        var columns = [Int]()
        for x in 0..<width where (0..<height).contains(where: { pixels[$0 * width + x] >> 24 != 0 }) {
            columns.append(x)
        }
        let first = try XCTUnwrap(columns.first), last = try XCTUnwrap(columns.last)
        // (Glyph side bearings differ by a few pixels; shifted by the margin
        // it was off by twice the margin.)
        XCTAssertLessThanOrEqual(abs(first - (width - 1 - last)), 6, "centered, not shifted by the margin")
    }
}
