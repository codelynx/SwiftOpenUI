import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Which axes a `.frame` is flexible on, and where it places its content.
final class WebFrameFlexTests: XCTestCase {

    private func axes(width: Double? = nil, height: Double? = nil,
                      minWidth: Double? = nil, maxWidth: Double? = nil,
                      minHeight: Double? = nil, maxHeight: Double? = nil) -> SwiftOpenUI.Axis {
        webFrameFlexAxes(width: width, height: height, minWidth: minWidth, maxWidth: maxWidth,
                         minHeight: minHeight, maxHeight: maxHeight)
    }

    func testMaxWidthInfinityFills() {
        XCTAssertEqual(axes(maxWidth: .infinity), .horizontal)
    }

    /// ParityModifiers' "Flex" frame.
    func testMinMaxIsFlexibleWhereMaxExceedsMin() {
        XCTAssertEqual(axes(minWidth: 40, maxWidth: 100, minHeight: 20), .horizontal)
        XCTAssertEqual(axes(minWidth: 100, maxWidth: 300, minHeight: 50, maxHeight: 150),
                       [.horizontal, .vertical])
    }

    func testFixedSizeAndMinOnlyAreNotFlexible() {
        XCTAssertEqual(axes(width: 200, height: 100), [])
        XCTAssertEqual(axes(minHeight: 180), [])
        XCTAssertEqual(axes(minWidth: 50, maxWidth: 50), [])
    }

    func testPlacement() {
        XCTAssertTrue(webFramePlacement(.center) == ("center", "center"))
        XCTAssertTrue(webFramePlacement(.topLeading) == ("flex-start", "flex-start"))
        XCTAssertTrue(webFramePlacement(.bottomTrailing) == ("flex-end", "flex-end"))
        XCTAssertTrue(webFramePlacement(.leading) == ("flex-start", "center"))
    }
}
