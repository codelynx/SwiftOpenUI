import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// `.shadow(color:radius:x:y:)` on Web: SwiftUI's radius is about the blur's
/// standard deviation, so the CSS blur length is twice the radius.
final class WebShadowTests: XCTestCase {

    func testBlurLengthIsTwiceTheRadius() {
        let css = webBoxShadowCSS(x: 0, y: 0, radius: 4, color: .gray)
        XCTAssertTrue(css.hasPrefix("0.0px 0.0px 8.0px "), css)
    }

    func testOffsetIsKept() {
        let css = webBoxShadowCSS(x: 4, y: 4, radius: 3, color: .black)
        XCTAssertTrue(css.hasPrefix("4.0px 4.0px 6.0px "), css)
    }

    func testZeroRadiusIsHard() {
        let css = webBoxShadowCSS(x: 2, y: 2, radius: 0, color: .black)
        XCTAssertTrue(css.hasPrefix("2.0px 2.0px 0.0px "), css)
    }
}
