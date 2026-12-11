import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb
import SwiftOpenUISymbols

/// Image(material:) / Image(systemName:) on Web: glyphs from the bundled
/// Material Symbols font, as GTK4 and Win32 draw them.
final class WebSymbolTests: XCTestCase {

    func testSystemNameMapsToMaterial() {
        XCTAssertEqual(webMaterialName(forSystemName: "house"), "home")
        XCTAssertEqual(webMaterialName(forSystemName: "magnifyingglass"), "search")
    }

    /// As GTK4: an SF name the map doesn't know draws the placeholder glyph.
    func testUnmappedSystemNameUsesThePlaceholder() {
        XCTAssertEqual(webMaterialName(forSystemName: "definitely.not.a.real.sf.symbol"),
                       SFSymbolCompatibility.missingSymbolPlaceholderName)
    }

    func testSymbolCSSUsesTheBundledFontWithLigatures() {
        let css = webMaterialSymbolCSS(scale: .medium)
        XCTAssertTrue(css.contains("font-family: 'Material Symbols Rounded';"))
        XCTAssertTrue(css.contains("font-feature-settings: 'liga';"))
        // No fixed color: .foregroundColor's color is inherited.
        XCTAssertFalse(css.contains("color:"))
    }

    /// Without .font() a symbol is its image scale's point size; inside
    /// .font() the font's size, scaled by .imageScale relative to .medium.
    func testSymbolSizeFollowsTheFontAndImageScale() {
        XCTAssertTrue(webMaterialSymbolCSS(scale: .medium)
            .contains("font-size: calc(var(--swiftopenui-font-size, 20px) * 1);"))
        XCTAssertTrue(webMaterialSymbolCSS(scale: .large)
            .contains("font-size: calc(var(--swiftopenui-font-size, 20px) * 1.2);"))
        XCTAssertTrue(webMaterialSymbolCSS(scale: .small)
            .contains("font-size: calc(var(--swiftopenui-font-size, 20px) * 0.7);"))
    }

    /// The sizes .font() renders with on Web, which symbols inside take.
    func testWebFontPointSizes() {
        XCTAssertEqual(webFontPointSize(.body), 17)
        XCTAssertEqual(webFontPointSize(.largeTitle), 34)
        XCTAssertEqual(webFontPointSize(.caption), 12)
        XCTAssertEqual(webFontPointSize(.system(size: 40)), 40)
    }

    /// web/build-wasm.sh copies the fonts to fonts/ beside the page.
    func testFontIsServedBesideThePage() {
        XCTAssertEqual(webSymbolFontURL, "fonts/MaterialSymbolsRounded-Regular.ttf")
    }
}

/// SF `.fill` names draw in the filled Material Symbols instance (#419),
/// so `star.fill` and `heart.fill` are filled as on macOS (N1 in the 76
/// layout comparison). Win32's counterpart is `Win32IconFontTests`.
final class WebFilledSymbolTests: XCTestCase {

    private func family(_ css: String) -> String? {
        guard let start = css.range(of: "font-family: '") else { return nil }
        return String(css[start.upperBound...].prefix { $0 != "'" })
    }

    func testFillNameUsesTheFilledFamily() {
        XCTAssertTrue(webSystemSymbolIsFilled("star.fill"))
        XCTAssertTrue(webSystemSymbolIsFilled("heart.fill"))
        XCTAssertEqual(family(webMaterialSymbolCSS(scale: .medium, filled: webSystemSymbolIsFilled("star.fill"))),
                       MaterialSymbolsResources.roundedFilledFamilyName)
    }

    func testOutlinedNameUsesTheOutlinedFamily() {
        XCTAssertFalse(webSystemSymbolIsFilled("star"))
        XCTAssertFalse(webSystemSymbolIsFilled("gear"))
        XCTAssertEqual(family(webMaterialSymbolCSS(scale: .medium, filled: webSystemSymbolIsFilled("star"))),
                       MaterialSymbolsResources.roundedRegularFamilyName)
    }

    /// An unknown `.fill` name draws the outlined placeholder.
    func testPlaceholderStaysOutlined() {
        XCTAssertFalse(webSystemSymbolIsFilled("no.such.symbol.fill"))
    }

    /// A resized symbol keeps its family: the size comes from the font's
    /// custom property, the family from the glyph's own style.
    func testFilledSurvivesAFontAndImageScale() {
        let css = webMaterialSymbolCSS(scale: .large, filled: true)
        XCTAssertEqual(family(css), MaterialSymbolsResources.roundedFilledFamilyName)
        XCTAssertTrue(css.contains("var(\(webSymbolFontSizeProperty)"))
        XCTAssertTrue(webFontCSS(.system(size: 40)).hasPrefix("font-size: 40.0px;"))
        XCTAssertFalse(webFontCSS(.system(size: 40)).contains("font-family"))
    }

    /// Both faces are registered, each served beside the page.
    func testBothFontFacesAreRegistered() {
        XCTAssertEqual(webSymbolFontFaces.map(\.family),
                       [MaterialSymbolsResources.roundedRegularFamilyName, MaterialSymbolsResources.roundedFilledFamilyName])
        XCTAssertEqual(webSymbolFontFaces.map(\.url),
                       ["fonts/MaterialSymbolsRounded-Regular.ttf", "fonts/MaterialSymbolsRounded-Regular-Filled.ttf"])
    }
}
