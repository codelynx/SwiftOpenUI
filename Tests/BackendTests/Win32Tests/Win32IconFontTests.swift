import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

private var testWindow: HWND!
private let testClassName: [WCHAR] = Array("SwiftUIIconFontTest".utf16) + [0]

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
            testWindow = CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                                         0, 0, 400, 300, nil, nil, hInstance, nil)
        }
    }
    return RenderContext(parent: testWindow, hInstance: hInstance)
}

/// Face name and pixel height of the font a control currently uses.
private func controlFont(_ hwnd: HWND) -> (face: String, height: Int32)? {
    let raw = SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)
    guard raw != 0, let hfont = HFONT(bitPattern: Int(raw)) else { return nil }
    var lf = LOGFONTW()
    guard GetObjectW(hfont, Int32(MemoryLayout<LOGFONTW>.size), &lf) != 0 else { return nil }
    let face = withUnsafeBytes(of: lf.lfFaceName) { raw in
        String(decoding: raw.bindMemory(to: WCHAR.self).prefix { $0 != 0 }, as: UTF16.self)
    }
    return (face, abs(lf.lfHeight))
}

private func size(_ hwnd: HWND) -> (Int32, Int32) {
    var r = RECT(); GetWindowRect(hwnd, &r)
    return (r.right - r.left, r.bottom - r.top)
}

final class Win32IconFontTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// `MaterialSymbolsResources.roundedRegularFamilyName` (that module isn't
    /// a dependency of this test target).
    private let iconFamily = "Material Symbols Rounded"
    /// `MaterialSymbolsResources.roundedFilledFamilyName`.
    private let filledFamily = "Material Symbols Rounded Filled"

    /// Without `.font()`, the glyph is sized by its image scale.
    func testIconWithoutFontUsesImageScaleSize() throws {
        let ctx = testContext()
        let hwnd = try XCTUnwrap(winRenderView(Image(systemName: "star"), in: ctx))
        let font = try XCTUnwrap(controlFont(hwnd))
        XCTAssertEqual(font.face, iconFamily)
        XCTAssertEqual(font.height, Int32(Double(ImageScale.medium.pointSize) * dpiScaleFactor(for: ctx.parent)))
    }

    /// `.font()` sets the glyph size but keeps the icon family (a Segoe UI
    /// font would render the codepoint as notdef), and the box follows.
    func testFontSizeAppliesToIconInIconFamily() throws {
        let ctx = testContext()
        let hwnd = try XCTUnwrap(winRenderView(
            Image(systemName: "star").font(.system(size: 40)), in: ctx))
        let font = try XCTUnwrap(controlFont(hwnd))
        XCTAssertEqual(font.face, iconFamily)
        let expected = Int32((Double(Int32(40 * dpiScaleFactor(for: ctx.parent))) * win32SymbolEmPerFontSize).rounded())
        XCTAssertEqual(font.height, expected)
        // The box fits the glyph, inside the em.
        let box = size(hwnd)
        XCTAssertTrue(box.0 > expected / 2 && box.0 <= expected && box.1 > expected / 2 && box.1 <= expected,
                      "box \(box) for em \(expected)")
    }

    /// An SF `.fill` name draws in the filled companion font (M-Symbols-3b);
    /// its outlined counterpart in the outlined one.
    func testFillNamesUseTheFilledFamily() throws {
        let ctx = testContext()
        for (name, family) in [("star.fill", filledFamily), ("heart.fill", filledFamily), ("person.fill", filledFamily),
                               ("star", iconFamily), ("heart", iconFamily)] {
            let hwnd = try XCTUnwrap(winRenderView(Image(systemName: name), in: ctx))
            XCTAssertEqual(try XCTUnwrap(controlFont(hwnd)).face, family, name)
        }
    }

    /// `.font()` resizes a filled symbol and keeps it filled.
    func testFontKeepsAFilledSymbolFilled() throws {
        let ctx = testContext()
        let hwnd = try XCTUnwrap(winRenderView(Image(systemName: "star.fill").font(.system(size: 40)), in: ctx))
        let font = try XCTUnwrap(controlFont(hwnd))
        XCTAssertEqual(font.face, filledFamily)
        XCTAssertEqual(font.height, Int32((Double(Int32(40 * dpiScaleFactor(for: ctx.parent))) * win32SymbolEmPerFontSize).rounded()))
    }

    /// The filled heart really is filled: drawn at the same size, it has
    /// far more ink than the outlined one (a missing font would draw the
    /// same fallback glyph for both). A heart, not a star: a star's thick
    /// outline already covers most of it.
    func testFilledGlyphHasMoreInk() throws {
        let ctx = testContext()
        func ink(_ name: String) throws -> Int {
            // Large, where a fill and an outline differ clearly.
            let hwnd = try XCTUnwrap(winRenderView(Image(systemName: name).font(.system(size: 40)), in: ctx))
            let raw = SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)
            let hfont = try XCTUnwrap(HFONT(bitPattern: Int(raw)))
            var buffer = [WCHAR](repeating: 0, count: 8)
            GetWindowTextW(hwnd, &buffer, 8)
            let screen = GetDC(nil)
            defer { ReleaseDC(nil, screen) }
            let dc = CreateCompatibleDC(screen)
            defer { DeleteDC(dc) }
            let side: Int32 = 128
            let bitmap = CreateCompatibleBitmap(screen, side, side)
            defer { DeleteObject(bitmap) }
            let oldBitmap = SelectObject(dc, bitmap)
            let oldFont = SelectObject(dc, hfont)
            var rect = RECT(left: 0, top: 0, right: side, bottom: side)
            FillRect(dc, &rect, GetStockObject(WHITE_BRUSH).map { HBRUSH(OpaquePointer($0)) })
            SetBkMode(dc, TRANSPARENT)
            DrawTextW(dc, buffer, -1, &rect, UINT(DT_SINGLELINE | DT_NOPREFIX))
            var count = 0
            for y in 0..<side { for x in 0..<side where GetPixel(dc, x, y) & 0xFF < 128 { count += 1 } }
            SelectObject(dc, oldFont)
            SelectObject(dc, oldBitmap)
            return count
        }
        let filled = try ink("heart.fill"), outlined = try ink("heart")
        XCTAssertGreaterThan(filled, outlined * 2, "filled \(filled) vs outlined \(outlined)")
    }

    /// A symbol with no font is the same as one under `.font(.body)`, as in
    /// SwiftUI, and its box is its glyph (a star is about 16 × 14 px at
    /// 100%, against 14.5 × 14 pt on macOS), not the font height plus room.
    func testPlainSymbolMatchesBodyAndFitsItsGlyph() throws {
        let ctx = testContext()
        let plain = try XCTUnwrap(winRenderView(Image(systemName: "star.fill"), in: ctx))
        let body = try XCTUnwrap(winRenderView(Image(systemName: "star.fill").font(.body), in: ctx))
        XCTAssertEqual(try XCTUnwrap(controlFont(plain)).height, try XCTUnwrap(controlFont(body)).height)
        XCTAssertTrue(size(plain) == size(body), "plain \(size(plain)) vs body \(size(body))")
        let em = try XCTUnwrap(controlFont(plain)).height
        XCTAssertLessThan(size(plain).0, em + px(4, for: ctx.parent), "narrower than the old font-height box")
        XCTAssertLessThan(size(plain).1, em, "shorter than the em")
        XCTAssertGreaterThan(size(plain).1, em / 2)
    }

    /// `.imageScale` scales relative to the font, as in SwiftUI.
    func testImageScaleIsRelativeToFont() throws {
        let ctx = testContext()
        let hwnd = try XCTUnwrap(winRenderView(
            Image(systemName: "star").imageScale(.large).font(.system(size: 40)), in: ctx))
        let font = try XCTUnwrap(controlFont(hwnd))
        let ratio = Double(ImageScale.large.pointSize) / Double(ImageScale.medium.pointSize)
        let fontPx = Double(Int32(40 * dpiScaleFactor(for: ctx.parent)))
        XCTAssertEqual(font.height, Int32((fontPx * win32SymbolEmPerFontSize * ratio).rounded()))
    }

    /// A `.font()` on a container sizes icons inside it, and text beside
    /// the icon still gets the text font.
    func testContainerFontReachesNestedIconAndText() throws {
        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(
            HStack { Image(systemName: "star"); Text("Star") }.font(.system(size: 30)), in: ctx))
        var faces: [String: Int32] = [:]
        var child = GetWindow(root, UINT(GW_CHILD))
        while let c = child {
            if let f = controlFont(c) { faces[f.face] = f.height }
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
        let expected = Int32(30 * dpiScaleFactor(for: ctx.parent))
        XCTAssertEqual(faces[iconFamily], Int32((Double(expected) * win32SymbolEmPerFontSize).rounded()))
        XCTAssertEqual(faces["Segoe UI"], expected)
    }
}
