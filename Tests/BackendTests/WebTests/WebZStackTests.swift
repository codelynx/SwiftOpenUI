import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// How a ZStack places a child smaller than the stack on Web.
final class WebZStackTests: XCTestCase {

    func testCenterByDefault() {
        let placement = webZStackPlacement(.center)
        XCTAssertEqual(placement.justify, "center")
        XCTAssertEqual(placement.align, "center")
    }

    /// zstack-top-leading: the text sits at (0, 0).
    func testTopLeading() {
        let placement = webZStackPlacement(.topLeading)
        XCTAssertEqual(placement.justify, "start")
        XCTAssertEqual(placement.align, "start")
    }

    /// zstack-bottom-trailing: the text sits in the bottom-right corner.
    func testBottomTrailing() {
        let placement = webZStackPlacement(.bottomTrailing)
        XCTAssertEqual(placement.justify, "end")
        XCTAssertEqual(placement.align, "end")
    }

    func testEdgesCenterTheOtherAxis() {
        XCTAssertEqual(webZStackPlacement(.leading).justify, "start")
        XCTAssertEqual(webZStackPlacement(.leading).align, "center")
        XCTAssertEqual(webZStackPlacement(.top).justify, "center")
        XCTAssertEqual(webZStackPlacement(.top).align, "start")
    }
}
