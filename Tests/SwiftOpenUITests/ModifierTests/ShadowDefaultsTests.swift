import XCTest
@testable import SwiftOpenUI

final class ShadowDefaultsTests: XCTestCase {
    /// As in SwiftUI, a shadow is centered under the view unless an
    /// offset is given.
    func testShadowIsNotOffsetByDefault() {
        let view = Text("Card").shadow(radius: 4)
        XCTAssertEqual(view.x, 0)
        XCTAssertEqual(view.y, 0)
        XCTAssertEqual(view.radius, 4)
    }

    func testExplicitOffsetIsKept() {
        let view = Text("Card").shadow(color: .black, radius: 3, x: 4, y: 4)
        XCTAssertEqual(view.x, 4)
        XCTAssertEqual(view.y, 4)
    }
}
