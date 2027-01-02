import XCTest
import SwiftOpenUI

final class PathShapeTests: XCTestCase {
    func testPathIsBuiltInAClosureAndIsAShape() {
        let path = Path { $0.addArc(center: .zero, radius: 2, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false) }
        guard case .arc(_, _, let start, let end, _) = path.path(in: .zero).elements.first else {
            return XCTFail("no arc")
        }
        XCTAssertEqual(start, 0, accuracy: 1e-9)
        XCTAssertEqual(end, .pi / 2, accuracy: 1e-9)
    }

    func testTrimKeepsPartOfALine() {
        let line = Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: 100, y: 0))
        }
        XCTAssertEqual(ends(line.trim(from: 0.25, to: 0.75).path(in: .zero)), [25, 0, 75, 0])
        XCTAssertTrue(line.trim(from: 0.5, to: 0.5).path(in: .zero).isEmpty)
    }

    func testTrimOfACircleStartsAtThreeOClockAndGoesClockwise() {
        let quarter = Circle().trim(from: 0, to: 0.25).path(in: CGRect(x: 0, y: 0, width: 20, height: 20))
        XCTAssertEqual(ends(quarter), [20, 10, 10, 20])
    }

    func testStrokeWithoutAColorUsesTheForegroundColor() {
        XCTAssertTrue(Circle().stroke(style: StrokeStyle(lineWidth: 2)).usesForegroundColor)
        XCTAssertFalse(Circle().stroke(.red, lineWidth: 2).usesForegroundColor)
    }

    private func ends(_ path: Path) -> [Double] {
        var points: [CGPoint] = []
        for element in path.elements {
            switch element {
            case .moveTo(let point), .lineTo(let point): points.append(point)
            default: continue
            }
        }
        guard let first = points.first, let last = points.last else { return [] }
        return [first.x, first.y, last.x, last.y].map { (Double($0) * 100).rounded() / 100 }
    }
}
