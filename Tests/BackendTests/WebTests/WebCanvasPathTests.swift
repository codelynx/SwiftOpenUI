import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Path → Canvas2D mapping behind the Web `DrawingContext.stroke(_:with:style:)`
/// and `fill(_:with:)`.
final class WebCanvasPathTests: XCTestCase {

    func testLinesAndClose() {
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 2))
        path.addLine(to: CGPoint(x: 3, y: 4))
        path.closeSubpath()
        XCTAssertEqual(webCanvasPathOps(path), [.moveTo(1, 2), .lineTo(3, 4), .closePath])
    }

    func testCurveOrdersControlPointsFirst() {
        var path = Path()
        path.addCurve(to: CGPoint(x: 9, y: 9),
                      control1: CGPoint(x: 1, y: 2), control2: CGPoint(x: 3, y: 4))
        XCTAssertEqual(webCanvasPathOps(path), [.bezierCurveTo(1, 2, 3, 4, 9, 9)])
    }

    func testArcClockwiseMapsToAnticlockwise() {
        var path = Path()
        path.addArc(center: CGPoint(x: 10, y: 10), radius: 5,
                    startAngle: 0, endAngle: .pi, clockwise: true)
        path.addArc(center: CGPoint(x: 10, y: 10), radius: 5,
                    startAngle: 0, endAngle: .pi, clockwise: false)
        XCTAssertEqual(webCanvasPathOps(path), [
            .arc(10, 10, 5, 0, .pi, anticlockwise: true),
            .arc(10, 10, 5, 0, .pi, anticlockwise: false),
        ])
    }

    func testEllipseStartsAtItsRightmostPoint() {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addEllipse(in: CGRect(x: 10, y: 20, width: 40, height: 20))
        XCTAssertEqual(webCanvasPathOps(path), [
            .moveTo(0, 0),
            .moveTo(50, 30),
            .ellipse(30, 30, 20, 10),
        ])
    }

    func testDegenerateEllipseIsSkipped() {
        var path = Path()
        path.addEllipse(in: CGRect(x: 0, y: 0, width: 0, height: 10))
        XCTAssertEqual(webCanvasPathOps(path), [])
    }

    func testGradientStopColor() {
        XCTAssertEqual(webCanvasColor(Color(red: 1, green: 0.5, blue: 0, opacity: 0.25)),
                       "rgba(255, 128, 0, 0.25)")
    }

    func testCanvasHasTheScreensPixels() {
        XCTAssertEqual(webCanvasScale(width: 600, height: 400, pixelRatio: 1), 1)
        XCTAssertEqual(webCanvasScale(width: 600, height: 400, pixelRatio: 2), 2)
        XCTAssertEqual(webCanvasScale(width: 600, height: 400, pixelRatio: 1.5), 1.5)
        XCTAssertEqual(webCanvasScale(width: 600, height: 400, pixelRatio: 0.5), 0.5)
        XCTAssertEqual(webCanvasScale(width: 0, height: 0, pixelRatio: 2), 2)
        XCTAssertEqual(webCanvasScale(width: 600, height: 400, pixelRatio: 0), 1)
    }

    /// A bitmap of more than 16,777,216 pixels stays empty in Safari on iOS.
    func testLargeCanvasGetsFewerPixels() {
        XCTAssertEqual(webCanvasScale(width: 4096, height: 1024, pixelRatio: 3), 2, accuracy: 1e-9)
        XCTAssertEqual(webCanvasScale(width: 8000, height: 8000, pixelRatio: 2), 1)
    }
}
