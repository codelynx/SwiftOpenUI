import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Each text style draws at SwiftUI's weight: only `.headline` is semibold.
/// `.largeTitle`, `.title` and `.title2` were bold on Web and `.title3`
/// semibold (the "Title" in ParityViewsLayout's Default spacing section).
/// Win32's counterpart is `Win32FontWeightTests` (#408).
final class WebFontWeightTests: XCTestCase {

    /// The `font-weight` a `.font(_:)` sets, or nil when it leaves the
    /// weight alone (regular, unless a `.bold()` around it says otherwise).
    private func weight(_ font: Font) -> String? {
        let css = webFontCSS(font)
        guard let range = css.range(of: "font-weight: ") else { return nil }
        return String(css[range.upperBound...].prefix { $0 != ";" })
    }

    func testOnlyHeadlineIsSemibold() {
        XCTAssertEqual(weight(.headline), "600")
        let regular: [(String, Font)] = [
            ("largeTitle", .largeTitle), ("title", .title), ("title2", .title2), ("title3", .title3),
            ("subheadline", .subheadline), ("body", .body), ("callout", .callout),
            ("footnote", .footnote), ("caption", .caption), ("caption2", .caption2),
        ]
        for (name, font) in regular {
            XCTAssertNil(weight(font), name)
        }
    }

    /// The sizes don't change.
    func testPresetSizesAreKept() {
        XCTAssertTrue(webFontCSS(.largeTitle).hasPrefix("font-size: 34px;"))
        XCTAssertTrue(webFontCSS(.title3).hasPrefix("font-size: 20px;"))
        XCTAssertTrue(webFontCSS(.headline).hasPrefix("font-size: 17px;"))
        XCTAssertTrue(webFontCSS(.caption2).hasPrefix("font-size: 11px;"))
    }

    /// A custom font keeps the weight it names.
    func testCustomWeightIsKept() {
        XCTAssertEqual(webFontCSS(.system(size: 56, weight: .thin)), "font-size: 56.0px; font-weight: 200;")
        XCTAssertEqual(weight(.system(size: 16, weight: .bold)), "700")
    }
}
