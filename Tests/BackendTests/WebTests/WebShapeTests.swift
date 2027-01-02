import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

final class WebShapeTests: XCTestCase {

    // MARK: - Shape views

    func testCirclePathIsNotEmpty() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let path = Circle().path(in: rect)
        XCTAssertFalse(path.isEmpty)
    }

    func testRectanglePathIsNotEmpty() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let path = SwiftOpenUI.Rectangle().path(in: rect)
        XCTAssertFalse(path.isEmpty)
    }

    func testRoundedRectangleStoresCornerRadius() {
        let shape = RoundedRectangle(cornerRadius: 12)
        XCTAssertEqual(shape.cornerRadius, 12)
    }

    func testCapsulePathIsNotEmpty() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 50)
        let path = Capsule().path(in: rect)
        XCTAssertFalse(path.isEmpty)
    }

    func testEllipsePathIsNotEmpty() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let path = Ellipse().path(in: rect)
        XCTAssertFalse(path.isEmpty)
    }

    // MARK: - Outline in the view's size

    /// A circle stays round in a wide view, in its middle.
    func testCircleIsInscribed() {
        let data = webSVGPathData(Circle(), width: 100, height: 40)
        XCTAssertTrue(data.contains("M70.0 20.0"), data)
        XCTAssertTrue(data.contains("30.0 20.0"), data)
    }

    /// The corner radius is in points, whatever the view's size.
    func testCornerRadiusDoesNotScale() {
        for width in [40.0, 400.0] {
            let data = webSVGPathData(RoundedRectangle(cornerRadius: 5), width: width, height: 30)
            XCTAssertTrue(data.contains("\(width - 5) 0.0"), data)
        }
    }

    // MARK: - FilledShape

    func testFillReturnsFilledShape() {
        let filled = Circle().fill(.red)
        XCTAssertEqual(filled.color.red, 1.0)
        XCTAssertEqual(filled.color.green, 0.0)
    }

    func testFilledShapePreservesShape() {
        let filled = RoundedRectangle(cornerRadius: 8).fill(.blue)
        XCTAssertEqual(filled.shape.cornerRadius, 8)
    }

    // MARK: - StrokedShape

    func testStrokeReturnsStrokedShape() {
        let stroked = Circle().stroke(.red, lineWidth: 3)
        XCTAssertEqual(stroked.style.lineWidth, 3)
        XCTAssertEqual(stroked.color.red, 1.0)
    }

    func testStrokeWithStylePreservesStyle() {
        let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .bevel)
        let stroked = SwiftOpenUI.Rectangle().stroke(.blue, style: style)
        XCTAssertEqual(stroked.style.lineWidth, 2)
        XCTAssertEqual(stroked.style.lineCap, .round)
        XCTAssertEqual(stroked.style.lineJoin, .bevel)
    }

    // MARK: - Modifier chaining

    func testShapeWithFrameAndFill() {
        // Verify chaining compiles and stores correct values
        let view = Circle().fill(.green).frame(width: 50, height: 50)
        XCTAssertEqual(view.width, 50)
        XCTAssertEqual(view.height, 50)
    }

    // MARK: - RoundedCornerStyle

    func testRoundedCornerStyleEquatable() {
        XCTAssertEqual(RoundedCornerStyle.circular, RoundedCornerStyle.circular)
        XCTAssertNotEqual(RoundedCornerStyle.circular, RoundedCornerStyle.continuous)
    }
}
