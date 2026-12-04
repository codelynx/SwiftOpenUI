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

    /// web/build-wasm.sh and web/run.sh copy the font to fonts/ beside the page.
    func testFontIsServedBesideThePage() {
        XCTAssertEqual(webSymbolFontURL, "fonts/MaterialSymbolsRounded-Regular.ttf")
    }
}
