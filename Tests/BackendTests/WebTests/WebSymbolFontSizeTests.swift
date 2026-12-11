import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb
import SwiftOpenUISymbols

/// A symbol's em on Web: (the font in effect, or Web's body size with no
/// font) × 20/14 × the `.imageScale` ratio to `.medium`, the rule Win32 and
/// GTK4 follow (84-symbol-sizes findings 1 and 2).
final class WebSymbolFontSizeTests: XCTestCase {

    /// The em the symbol CSS gives under the font-size property `fontSize`
    /// (nil: unset, no .font()), read back from its `calc()`.
    private func em(_ css: String, fontSize: Double?) -> Double? {
        guard let start = css.range(of: "font-size: calc(var(\(webSymbolFontSizeProperty), "),
              let px = css[start.upperBound...].range(of: "px) * "),
              let end = css[px.upperBound...].range(of: ");") else { return nil }
        guard let fallback = Double(css[start.upperBound..<px.lowerBound]),
              let factor = Double(css[px.upperBound..<end.lowerBound]) else { return nil }
        return (fontSize ?? fallback) * factor
    }

    /// The size a `.font()` wrapper hands the symbols inside.
    private func wrapperSize(_ font: Font) -> Double? {
        let css = webFontWrapperCSS(font)
        guard let r = css.range(of: "\(webSymbolFontSizeProperty): "),
              let px = css[r.upperBound...].range(of: "px;") else { return nil }
        return Double(css[r.upperBound..<px.lowerBound])
    }

    private func symbolEm(_ font: Font?, _ scale: ImageScale = .medium) -> Double {
        em(webMaterialSymbolCSS(scale: scale), fontSize: font.flatMap(wrapperSize)) ?? 0
    }

    func testNoFontIsTheSameAsBody() {
        XCTAssertEqual(symbolEm(nil), symbolEm(.body), accuracy: 0.001)
        XCTAssertEqual(symbolEm(nil), 17 * 20 / 14, accuracy: 0.001)
    }

    func testTitleAndExplicitSize() {
        XCTAssertEqual(symbolEm(.title), 28 * 20 / 14, accuracy: 0.001)   // 40
        XCTAssertEqual(symbolEm(.system(size: 40)), 40 * 20 / 14, accuracy: 0.001) // ≈ 57.1
    }

    func testImageScaleOrdersWithinAFont() {
        let font = Font.system(size: 40)
        XCTAssertLessThan(symbolEm(font, .small), symbolEm(font, .medium))
        XCTAssertLessThan(symbolEm(font, .medium), symbolEm(font, .large))
        XCTAssertEqual(symbolEm(font, .large), 40 * 20 / 14 * 1.2, accuracy: 0.001)
    }

    /// Each wrapper sets the property itself, so the innermost .font()
    /// (the nearest ancestor setting it) wins.
    func testNestedFontInnermostWins() {
        XCTAssertEqual(wrapperSize(.caption), 12)
        XCTAssertEqual(wrapperSize(.system(size: 40)), 40)
        XCTAssertTrue(webFontWrapperCSS(.title).hasPrefix(webFontCSS(.title)))
    }

    func testFilledStaysFilledWhenResized() {
        let css = webMaterialSymbolCSS(scale: .large, filled: true)
        XCTAssertTrue(css.contains("font-family: '\(MaterialSymbolsResources.roundedFilledFamilyName)';"))
        XCTAssertEqual(em(css, fontSize: 40) ?? 0, 40 * 20 / 14 * 1.2, accuracy: 0.001)
    }

    /// The box is the em square, a block so a .font() wrapper's line height
    /// can't make it taller than the glyph.
    func testBoxIsTheEmSquare() {
        let css = webMaterialSymbolCSS(scale: .medium)
        XCTAssertTrue(css.contains("display: block;"))
        XCTAssertTrue(css.contains("width: 1em; height: 1em;"))
        XCTAssertTrue(css.contains("line-height: 1;"))
    }

    func testFactorMatchesWin32AndGTK4() {
        XCTAssertEqual(webSymbolEmPerFontSize, 20.0 / 14, accuracy: 1e-12)
    }
}
