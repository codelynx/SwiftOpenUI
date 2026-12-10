import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// Draws `view` with Direct2D into a white `width` x `height` bitmap at
/// 1x and returns its pixels (0x00RRGGBB, rows top-down).
private func drawn<V: View>(_ view: V, width: Int, height: Int,
                            at rect: (x: Float, y: Float, w: Float, h: Float)? = nil) -> [UInt32] {
    guard let factory = D2DRenderer.shared.d2dFactory else { return [] }
    var target: D2DRenderTarget?
    guard d2d1_Factory_CreateDCRenderTarget(factory, &target) >= 0, let target else { return [] }
    defer { d2d1_DCRenderTarget_Release(target) }
    guard let memory = CreateCompatibleDC(nil) else { return [] }
    defer { DeleteDC(memory) }
    var info = BITMAPINFO()
    info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    info.bmiHeader.biWidth = LONG(width)
    info.bmiHeader.biHeight = -LONG(height)
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = DWORD(BI_RGB)
    var bits: UnsafeMutableRawPointer?
    guard let dib = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return [] }
    defer { DeleteObject(dib) }
    let previous = SelectObject(memory, dib)
    defer { SelectObject(memory, previous) }
    guard d2d1_DCRenderTarget_BindDC(target, memory, Int32(width), Int32(height)) >= 0,
          let brush = D2DRenderer.shared.createBrush(target, r: 0, g: 0, b: 0) else { return [] }
    defer { D2DRenderer.shared.releaseBrush(brush) }
    d2d1_RenderTarget_BeginDraw(target)
    d2d1_RenderTarget_Clear(target, 1, 1, 1, 1)
    let r = rect ?? (0, 0, Float(width), Float(height))
    d2dDraw(view, target: target, brush: brush, x: r.x, y: r.y, width: r.w, height: r.h, dpiScale: 1)
    _ = d2d1_RenderTarget_EndDraw(target)
    GdiFlush()
    let pixels = bits.bindMemory(to: UInt32.self, capacity: width * height)
    return (0..<(width * height)).map { pixels[$0] & 0xFFFFFF }
}

private func rgb(_ p: UInt32) -> (Int, Int, Int) { (Int(p >> 16 & 0xFF), Int(p >> 8 & 0xFF), Int(p & 0xFF)) }

// Modifiers drawn with Direct2D compose over any content Direct2D can draw,
// so `.opacity`, `.scaleEffect`, `.rotationEffect` and `.blur` reach a
// padded, colored label, not just bare text.
final class Win32D2DComposedTests: XCTestCase {
    func testAPaddedColoredLabelIsDrawnWithDirect2D() {
        let label = Text("Scale").padding(8).background(Color.green).foregroundColor(.white)
        XCTAssertTrue(isD2DRenderable(label))
        XCTAssertTrue(isD2DRenderable(label.scaleEffect(1.5)))
        XCTAssertFalse(isD2DRenderable(Button("Press") {}.padding(8)), "a control isn't")
        let text = d2dMeasure(Text("Scale"), dpiScale: 1)
        let size = d2dMeasure(label, dpiScale: 1)
        XCTAssertEqual(size.width, text.width + 16, accuracy: 0.01, "the padding adds to the size")
        XCTAssertEqual(size.height, text.height + 16, accuracy: 0.01)
    }

    func testBackgroundFillsAndForegroundColorsTheText() {
        let label = Text("WWW").padding(8).background(Color.green).foregroundColor(.white)
        let size = d2dMeasure(label, dpiScale: 1)
        let w = Int(size.width.rounded(.up)), h = Int(size.height.rounded(.up))
        let pixels = drawn(label, width: w, height: h, at: (0, 0, size.width, size.height))
        let corner = rgb(pixels[2 * w + 2])
        XCTAssertLessThan(corner.0, 60, "green background, not white")
        XCTAssertGreaterThan(corner.1, 100)
        // The text is white on the green, not the default black.
        let textPixels = pixels.filter { rgb($0).0 > 200 && rgb($0).2 > 200 }
        XCTAssertFalse(textPixels.isEmpty, "white text drawn over the background")
        XCTAssertFalse(pixels.contains { rgb($0) == (0, 0, 0) }, "no black text")
    }

    func testOpacityFadesNestedContent() {
        let pixels = drawn(Color(red: 0, green: 0, blue: 1).opacity(0.5), width: 10, height: 10)
        let (r, _, b) = rgb(pixels[55])
        XCTAssertEqual(r, 128, accuracy: 3, "half blue over white")
        XCTAssertEqual(b, 255, accuracy: 2)
    }

    func testScaleEffectScalesAboutTheCenter() {
        // A 20x20 red square scaled 2x about the center of a 20x20 slot
        // at (20, 20) covers (10...50) of a 60x60 bitmap.
        let square = Color(red: 1, green: 0, blue: 0).scaleEffect(2)
        let pixels = drawn(square, width: 60, height: 60, at: (20, 20, 20, 20))
        func isRed(_ x: Int, _ y: Int) -> Bool { let (r, g, _) = rgb(pixels[y * 60 + x]); return r > 200 && g < 50 }
        XCTAssertTrue(isRed(12, 12), "scaled past the slot's corner")
        XCTAssertTrue(isRed(47, 47))
        XCTAssertFalse(isRed(5, 5), "but not further")
        XCTAssertFalse(isRed(55, 55))
        XCTAssertEqual(d2dState.transform, .identity, "the transform is restored")
    }

    func testTransformsCompose() {
        // Scale 2 about the origin, then move by (5, 7): (1, 1) -> (7, 9).
        let m = D2DMatrix.scale(2, aboutX: 0, y: 0).then(.translation(5, 7))
        XCTAssertEqual(1 * m.a + 1 * m.c + m.dx, 7)
        XCTAssertEqual(1 * m.b + 1 * m.d + m.dy, 9)
        // A quarter turn about (10, 10) takes (20, 10) to (10, 20).
        let r = D2DMatrix.rotation(.pi / 2, aboutX: 10, y: 10)
        XCTAssertEqual(20 * r.a + 10 * r.c + r.dx, 10, accuracy: 0.001)
        XCTAssertEqual(20 * r.b + 10 * r.d + r.dy, 20, accuracy: 0.001)
    }
}
