import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// A Text is sized to its glyphs as its Static draws them, as SwiftUI sizes
/// it: GDI's extent in its own font, with no padding. It was DirectWrite's
/// measure padded twice (+8 × +4 px), so a text's background overran it,
/// centered text sat left of center and lines were 23 px for 19 px of text.
final class Win32TextSizeTests: XCTestCase {
    private var window: HWND!

    override func setUp() {
        super.setUp()
        window = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW),
                                 0, 0, 800, 600, nil, nil, GetModuleHandleW(nil)!, nil)
    }

    override func tearDown() {
        DestroyWindow(window)
        super.tearDown()
    }

    private func render<V: View>(_ view: V) throws -> HWND {
        try XCTUnwrap(winRenderView(view, in: RenderContext(parent: window, hInstance: GetModuleHandleW(nil)!)))
    }

    private func size(_ hwnd: HWND) -> (Int32, Int32) {
        var r = RECT()
        GetWindowRect(hwnd, &r)
        return (r.right - r.left, r.bottom - r.top)
    }

    /// GDI's extent of `text` in the control's own font.
    private func gdiExtent(_ hwnd: HWND, _ text: String) -> (Int32, Int32) {
        let hdc = GetDC(hwnd)
        defer { ReleaseDC(hwnd, hdc) }
        let font = HGDIOBJ(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0))))
        let old = SelectObject(hdc, font)
        defer { SelectObject(hdc, old) }
        var r = RECT(left: 0, top: 0, right: 100_000, bottom: 100_000)
        let units = Array(text.utf16) + [0]
        units.withUnsafeBufferPointer { _ = DrawTextW(hdc, $0.baseAddress, -1, &r, UINT(DT_CALCRECT | DT_NOPREFIX)) }
        return (r.right, r.bottom)
    }

    func testATextIsItsGlyphsWide() throws {
        for text in ["A", "CCC", "Item 1 (in Group)", "Count: 0"] {
            let hwnd = try render(Text(text))
            let extent = gdiExtent(hwnd, text)
            XCTAssertEqual(size(hwnd).0, extent.0, "\(text): as wide as it draws")
            XCTAssertEqual(size(hwnd).1, extent.1, "\(text): one line high")
            DestroyWindow(hwnd)
        }
    }

    /// Lines break at the text's newlines; it's as wide as its widest.
    func testAMultilineTextIsAsTallAsItsLines() throws {
        let hwnd = try render(Text("Tall\nMultiline\nText"))
        let line = gdiExtent(hwnd, "Multiline")
        XCTAssertEqual(size(hwnd).0, line.0, "the widest line's width")
        XCTAssertEqual(size(hwnd).1, 3 * line.1, "three lines")
    }

    /// A text under `.font()` is measured the same way, in its new font.
    func testATextWithAFontIsItsGlyphsWide() throws {
        let root = try render(Text("Headline").font(.headline))
        let label = try XCTUnwrap(root == window ? nil : ([root] + descendants(of: root)).first {
            hostedNodeKind(of: $0) == .text
        })
        let extent = gdiExtent(label, "Headline")
        XCTAssertEqual(size(label).0, extent.0)
        XCTAssertEqual(size(label).1, extent.1)
    }

    /// The natural size layout uses agrees with the created size, so an
    /// in-place text change doesn't resize a text that hasn't changed.
    func testNaturalSizeMatchesTheCreatedSize() throws {
        let hwnd = try render(Text("Spacing"))
        let natural = winTextControlNaturalSize(hwnd, text: "Spacing")
        XCTAssertEqual(natural.width, size(hwnd).0)
        XCTAssertEqual(natural.height, size(hwnd).1)
    }
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += descendants(of: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}
