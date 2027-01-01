import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// `.shadow(color:radius:x:y:)` on Web: SwiftUI's radius is about the blur's
/// standard deviation, as is the one of a CSS drop shadow, which has the shape
/// of what the view draws (#667).
final class WebShadowTests: XCTestCase {

    func testBlurIsTheRadius() {
        let css = webShadowCSS(x: 0, y: 0, radius: 4, color: .gray)
        XCTAssertTrue(css.hasPrefix("drop-shadow(0.0px 0.0px 4.0px "), css)
    }

    func testOffsetIsKept() {
        let css = webShadowCSS(x: 4, y: 4, radius: 3, color: .black)
        XCTAssertTrue(css.hasPrefix("drop-shadow(4.0px 4.0px 3.0px "), css)
    }

    func testZeroRadiusIsHard() {
        let css = webShadowCSS(x: 2, y: 2, radius: 0, color: .black)
        XCTAssertTrue(css.hasPrefix("drop-shadow(2.0px 2.0px 0.0px "), css)
    }
}
