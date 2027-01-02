import XCTest
@testable import SwiftOpenUI

/// Against SwiftUI's own pixels
/// (docs/proposals/canvas-gradients-drag-gesture.md).
final class ConicGradientPixelsTests: XCTestCase {
    private let stops = Gradient(colors: [
        Color(red: 1, green: 0, blue: 0), Color(red: 0, green: 1, blue: 0), Color(red: 0, green: 0, blue: 1),
    ]).paintStops

    private func pixels(_ width: Int, _ height: Int, angle: Double = 0, scaleX: Double = 1, scaleY: Double = 1,
                        dx: Double = 0) -> [UInt32] {
        conicGradientPixels(width: width, height: height, stops: stops, center: CGPoint(x: 50, y: 50),
                            startAngle: angle, transform: (scaleX, 0, 0, scaleY, dx, 0)) ?? []
    }

    private func check(_ pixel: UInt32, _ red: Int, _ green: Int, _ blue: Int, line: UInt = #line) {
        let parts = [24, 16, 8, 0].map { Int(pixel >> UInt32($0) & 255) }
        for (part, expected) in zip(parts, [255, red, green, blue]) {
            XCTAssertEqual(Double(part), Double(expected), accuracy: 3, "\(parts)", line: line)
        }
    }

    func testColorsAsInSwiftUI() {
        let image = pixels(100, 100)
        check(image[51 * 100 + 95], 252, 3, 0)
        check(image[95 * 100 + 50], 128, 126, 0)
        check(image[50 * 100 + 4], 1, 254, 0)
        check(image[4 * 100 + 50], 0, 127, 129)
        check(image[48 * 100 + 95], 0, 4, 252)
    }

    func testStartAngleTurnsIt() {
        // A quarter turn back: red begins at the top.
        check(pixels(100, 100, angle: -.pi / 2)[4 * 100 + 51], 252, 3, 0)
    }

    /// In a canvas scaled only in one direction the angles are the canvas's.
    func testFollowsTheTransform() {
        let plain = pixels(100, 100), image = pixels(210, 100, scaleX: 2, dx: 10)
        check(image[80 * 210 + 10 + 2 * 80], Int(plain[80 * 100 + 80] >> 16 & 255),
              Int(plain[80 * 100 + 80] >> 8 & 255), Int(plain[80 * 100 + 80] & 255))
    }

    func testAlphaIsApplied() {
        let image = conicGradientPixels(
            width: 4, height: 4, stops: [.init(color: .red.opacity(0.5), location: 0), .init(color: .red.opacity(0.5), location: 1)],
            center: CGPoint(x: 2, y: 2), startAngle: 0, transform: (1, 0, 0, 1, 0, 0))
        XCTAssertEqual(image?.first, 0x8080_0000)
    }

    func testNothingToDraw() {
        XCTAssertEqual(pixels(0, 10), [])
        XCTAssertEqual(pixels(10, 10, scaleX: 0), [])
    }
}
