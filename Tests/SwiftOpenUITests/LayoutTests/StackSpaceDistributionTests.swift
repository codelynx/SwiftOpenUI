import XCTest
@testable import SwiftOpenUI

/// The 11 cases measured in real SwiftUI for #131 (400 pt along the axis,
/// HStack(spacing: 0) unless noted). F80 is `Text("F").frame(width: 80)`.
final class StackSpaceDistributionTests: XCTestCase {
    private let spacer = StackFlexChild.spacer(minLength: defaultSpacerMinLength)
    private let color = StackFlexChild.flexible()

    private func assertSizes(_ children: [StackFlexChild], in available: Double = 400,
                             _ expected: [Double], file: StaticString = #filePath, line: UInt = #line) {
        let sizes = distributeStackSpace(available, children: children)
        XCTAssertEqual(sizes.count, expected.count, file: file, line: line)
        for (size, want) in zip(sizes, expected) {
            XCTAssertEqual(size, want, accuracy: 0.001, "\(sizes)", file: file, line: line)
        }
    }

    /// 1: F80, Color, Spacer, F60: the Spacer keeps its 8.
    func testFixedColorSpacerFixed() {
        assertSizes([.fixed(80), color, spacer, .fixed(60)], [80, 252, 8, 60])
    }

    /// 2: two Colors split what the Spacer's 8 leaves.
    func testTwoColorsAndSpacer() {
        assertSizes([color, color, spacer], [196, 196, 8])
    }

    /// 3: order doesn't matter.
    func testSpacerBetweenColors() {
        assertSizes([color, spacer, color], [196, 8, 196])
    }

    /// 4: a Spacer keeps its own minLength.
    func testSpacerMinLength50() {
        assertSizes([color, .spacer(minLength: 50)], [350, 50])
    }

    /// 5: minLength 0 leaves everything to the Color.
    func testSpacerMinLength0() {
        assertSizes([color, .spacer(minLength: 0)], [400, 0])
    }

    /// 6: a capped Color leaves the rest to the Spacer.
    func testCappedColorLeavesRestToSpacer() {
        assertSizes([.flexible(max: 100), spacer], [100, 300])
    }

    /// 7: a Color's min doesn't change the Spacer's 8.
    func testColorWithMinWidth() {
        assertSizes([.flexible(min: 300), spacer], [392, 8])
    }

    /// 8: with only Spacers flexible, they split the rest.
    func testOnlySpacersFlexible() {
        assertSizes([spacer, spacer, .fixed(80)], [160, 160, 80])
    }

    /// 9: default spacing adds no gap beside a Spacer, so the caller passes
    /// the full 400.
    func testDefaultSpacingNoGapBesideSpacer() {
        assertSizes([color, spacer], [392, 8])
    }

    /// 10: the higher layoutPriority takes everything first.
    func testLayoutPriority() {
        assertSizes([.flexible(priority: 1), color, spacer], [392, 0, 8])
    }

    /// 11: case 2 as a VStack, 600 tall.
    func testTwoColorsAndSpacerVertical() {
        assertSizes([color, color, spacer], in: 600, [296, 296, 8])
    }

    // MARK: - Edges

    func testMinimumsThatDontFitOverflow() {
        assertSizes([.fixed(300), .flexible(min: 200), spacer], [300, 200, 8])
    }

    func testEqualSharesRespectMinAndMax() {
        // Even share 120; the 200 min and the 50 max settle first.
        XCTAssertEqual(equalShares(360, limits: [(200, nil), (0, 50), (0, nil)]), [200, 50, 110])
    }

    func testAllFlexibleCappedWithoutSpacerLeavesSpace() {
        assertSizes([.flexible(max: 100), .fixed(50)], [100, 50])
    }
}
