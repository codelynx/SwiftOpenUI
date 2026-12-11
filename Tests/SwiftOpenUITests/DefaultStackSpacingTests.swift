import XCTest
@testable import SwiftOpenUI

/// SwiftUI's default stack spacing between kinds of views, as measured on
/// macOS (the `spacing-*` layout-parity fixtures).
final class DefaultStackSpacingTests: XCTestCase {
    func testTextNeighborsInAVStackTouch() {
        XCTAssertEqual(defaultStackSpacing(between: .text, and: .text, axis: .vertical), 0)
    }

    func testEveryOtherVerticalPairIsEight() {
        XCTAssertEqual(defaultStackSpacing(between: .text, and: .other, axis: .vertical), 8)
        XCTAssertEqual(defaultStackSpacing(between: .other, and: .text, axis: .vertical), 8)
        XCTAssertEqual(defaultStackSpacing(between: .other, and: .other, axis: .vertical), 8)
    }

    func testEveryHorizontalPairIsEight() {
        XCTAssertEqual(defaultStackSpacing(between: .text, and: .text, axis: .horizontal), 8)
        XCTAssertEqual(defaultStackSpacing(between: .text, and: .other, axis: .horizontal), 8)
    }

    func testVStackLayoutWithItsOwnGaps() {
        let sizes = [ViewSize(width: 20, height: 16), ViewSize(width: 40, height: 16), ViewSize(width: 30, height: 24)]
        let result = computeVStackLayout(childSizes: sizes, gaps: [0, 8], alignment: .leading)
        XCTAssertEqual(result.childPlacements.map(\.origin.y), [0, 16, 40])
        XCTAssertEqual(result.containerSize.height, 64)
        XCTAssertEqual(result.containerSize.width, 40)
    }

    func testUniformSpacingIsTheSameGapEverywhere() {
        let sizes = [ViewSize(width: 10, height: 10), ViewSize(width: 10, height: 10), ViewSize(width: 10, height: 10)]
        let uniform = computeVStackLayout(childSizes: sizes, spacing: 8)
        let gaps = computeVStackLayout(childSizes: sizes, gaps: [8, 8])
        XCTAssertEqual(uniform.childPlacements.map(\.origin.y), gaps.childPlacements.map(\.origin.y))
        XCTAssertEqual(uniform.containerSize.height, 46)
    }
}
