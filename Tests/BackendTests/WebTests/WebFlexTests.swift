import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// How an expanding child (a ScrollView, or a stack containing one) is sized
/// in a CSS flex container on Web.
final class WebFlexTests: XCTestCase {

    func testAttributeRoundTrip() {
        for axes: SwiftOpenUI.Axis in [[], .horizontal, .vertical, [.horizontal, .vertical]] {
            XCTAssertEqual(webFlexAxes(fromAttribute: webFlexAttributeValue(axes)), axes)
        }
        XCTAssertNil(webFlexAttributeValue([]))
        XCTAssertEqual(webFlexAttributeValue([.horizontal, .vertical]), "hv")
    }

    func testNoAxesAddsNoCSS() {
        XCTAssertTrue(webFlexChildCSS([], mainAxis: .horizontal).isEmpty)
    }

    func testMainAxisGrows() {
        let css = webFlexChildCSS(.horizontal, mainAxis: .horizontal)
        XCTAssertEqual(css.map(\.property), ["flex", "min-width"])
        XCTAssertEqual(css.map(\.value), ["1 1 0", "0"])
    }

    func testCrossAxisStretches() {
        let css = webFlexChildCSS(.horizontal, mainAxis: .vertical)
        XCTAssertEqual(css.map(\.property), ["align-self", "min-width"])
        XCTAssertEqual(css.map(\.value), ["stretch", "0"])
    }

    /// SimplePaint's 2-axis ScrollView in an HStack: grows in width, stretches in height.
    func testBothAxesInARow() {
        let css = webFlexChildCSS([.horizontal, .vertical], mainAxis: .horizontal)
        XCTAssertEqual(css.map(\.property), ["flex", "min-width", "align-self", "min-height"])
    }
}
