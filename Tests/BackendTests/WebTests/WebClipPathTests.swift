import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// The outline that `.clipShape` gives a custom shape on Web.
final class WebClipPathTests: XCTestCase {
    private func data(_ build: (inout Path) -> Void) -> String {
        var path = Path()
        build(&path)
        return webSVGPathData(path)
    }

    func testLinesAndCurves() {
        XCTAssertEqual(data {
            $0.move(to: CGPoint(x: 1, y: 2))
            $0.addLine(to: CGPoint(x: 3.5, y: 4))
            $0.addCurve(to: CGPoint(x: 9, y: 8), control1: CGPoint(x: 5, y: 6), control2: CGPoint(x: 7, y: 7))
            $0.closeSubpath()
        }, "M0 0M1.0 2.0L3.5 4.0C5.0 6.0 7.0 7.0 9.0 8.0Z")
    }

    /// An empty `path("")` isn't valid CSS, so nothing would be clipped.
    func testEmptyPathIsAPoint() {
        XCTAssertEqual(data { _ in }, "M0 0")
    }

    func testALineAfterACloseStartsAtTheSubpathsStart() {
        XCTAssertTrue(data {
            $0.move(to: CGPoint(x: 1, y: 1))
            $0.addLine(to: CGPoint(x: 2, y: 1))
            $0.closeSubpath()
            $0.addLine(to: CGPoint(x: 5, y: 5))
        }.hasSuffix("ZL5.0 5.0"))
    }

    /// As in SwiftUI: an ellipse leaves its rightmost point as the current one.
    func testALineAfterAnEllipseStartsThere() {
        XCTAssertTrue(data {
            $0.addEllipse(in: CGRect(x: 0, y: 0, width: 20, height: 20))
            $0.addLine(to: CGPoint(x: 40, y: 50))
        }.hasSuffix("20.0 10.0ZL40.0 50.0"))
    }

    func testLinesAndCurvesWithoutAStartAddNothing() {
        XCTAssertEqual(data {
            $0.addLine(to: CGPoint(x: 40, y: 50))
            $0.addCurve(to: CGPoint(x: 9, y: 8), control1: .zero, control2: .zero)
            $0.addLine(to: CGPoint(x: 0, y: 50))
        }, "M0 0")
    }

    func testHugeValuesStayValidCSS() {
        XCTAssertEqual(data {
            $0.move(to: CGPoint(x: -CGFloat.infinity, y: CGFloat.nan))
            $0.addLine(to: CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 50))
        }, "M0 0M-1000000.0 0L1000000.0 50.0")
    }

    func testAnArcIsJoinedToThePointBefore() {
        let arc = data {
            $0.move(to: .zero)
            $0.addArc(center: .zero, radius: 10, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        }
        XCTAssertTrue(arc.hasPrefix("M0 0M0.0 0.0L10.0 0.0C"), arc)
        XCTAssertTrue(arc.hasSuffix("0.0 10.0"), arc)
        XCTAssertEqual(arc.filter { $0 == "C" }.count, 1)
    }

    /// As measured in SwiftUI, in degrees (#692, #693).
    func testArcSweep() {
        let rows: [(Double, Double, Double, Double)] = [
            (0, 360, 360, -360), (360, 0, 360, -360), (0, -360, 360, -360), (-90, 270, 360, -360), (30, 390, 360, -360),
            (0, 720, 360, -360), (0, -720, 360, -360), (0, 540, 360, -180), (0, -540, 180, -360), (540, 0, 180, -360),
            (0, 450, 360, -270), (0, -450, 270, -360), (0, 90, 90, -270), (0, 0, 0, 0),
        ]
        for (start, end, sweep, clockwise) in rows {
            func degrees(_ isClockwise: Bool) -> Double {
                Double(webArcSweep(from: start * .pi / 180, to: end * .pi / 180, clockwise: isClockwise)) * 180 / .pi
            }
            XCTAssertEqual(degrees(false), sweep, accuracy: 0.001, "\(start) to \(end)")
            XCTAssertEqual(degrees(true), clockwise, accuracy: 0.001, "\(start) to \(end) clockwise")
        }
    }
}
