#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Arcs are drawn as SwiftUI draws them on macOS, full circles in both
/// directions too (#693). Drawn with Cairo on an image, without a display.
final class GTK4ArcTests: XCTestCase {
    /// The quarters that are drawn. An angle grows from the right to the bottom.
    private struct Quarters: OptionSet, CustomStringConvertible {
        let rawValue: Int
        static let bottomRight = Self(rawValue: 1), bottomLeft = Self(rawValue: 2)
        static let topLeft = Self(rawValue: 4), topRight = Self(rawValue: 8)
        static let all: Self = [.bottomRight, .bottomLeft, .topLeft, .topRight]
        static let top: Self = [.topLeft, .topRight]
        static let bottom: Self = [.bottomRight, .bottomLeft]
        var count: Int { rawValue.nonzeroBitCount }
        var description: String { "\(rawValue)" }
    }

    /// From, to, and what `clockwise: false` and `true` draw. Those before
    /// "the same rule" were measured in SwiftUI.
    private let arcs: [(from: Double, to: Double, other: Quarters, clockwise: Quarters)] = [
        (0, 360, .all, .all),
        (360, 0, .all, .all),
        (0, -360, .all, .all),
        (-90, 270, .all, .all),
        (30, 390, .all, .all),
        (0, 720, .all, .all),
        (0, 540, .all, .top),
        (0, 90, .bottomRight, [.bottomLeft, .topLeft, .topRight]),
        (0, 0, [], []),
        (0, -720, .all, .all),
        (0, -540, .bottom, .all),
        (540, 0, .top, .all),
        (0, -450, [.bottomRight, .bottomLeft, .topLeft], .all),
        (0, 450, .all, [.bottomLeft, .topLeft, .topRight]),
        // The same rule.
        (0, -360 * 1e9 - 180, .bottom, .all),
        (390, 30, .all, .all),
        (0, 360 * 1e9 + 180, .all, .top),
        (45, 45, [], []),
        (0, 180, .bottom, .top),
        (0, -90, [.bottomRight, .bottomLeft, .topLeft], .topRight),
        (270, 360, .topRight, [.bottomRight, .bottomLeft, .topLeft]),
        (270, 0, .topRight, [.bottomRight, .bottomLeft, .topLeft]),
    ]

    private func forEachArc(_ body: (_ from: Double, _ to: Double, _ clockwise: Bool, _ expected: Quarters, _ name: String) -> Void) {
        for arc in arcs {
            for clockwise in [false, true] {
                body(arc.from * .pi / 180, arc.to * .pi / 180, clockwise, clockwise ? arc.clockwise : arc.other,
                     "\(arc.from) to \(arc.to), clockwise \(clockwise)")
            }
        }
    }

    func testAFilledPie() {
        forEachArc { from, to, clockwise, expected, name in
            var path = Path()
            path.move(to: center)
            path.addArc(center: center, radius: 40, startAngle: from, endAngle: to, clockwise: clockwise)
            path.closeSubpath()
            let drawn = draw { $0.fill(path, with: .color(.black)) }
            XCTAssertEqual(drawn.area, Double(expected.count) * .pi * 400, accuracy: 15, name)
            XCTAssertEqual(drawn.quarters, expected, name)
        }
    }

    func testAStroke() {
        forEachArc { from, to, clockwise, expected, name in
            var path = Path()
            path.addArc(center: center, radius: 40, startAngle: from, endAngle: to, clockwise: clockwise)
            let drawn = draw { $0.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 4)) }
            XCTAssertEqual(drawn.area, Double(expected.count) * .pi * 80, accuracy: 15, name)
            XCTAssertEqual(drawn.quarters, expected, name)
        }
    }

    /// What is drawn next starts at the angle that was given.
    func testTheEnd() {
        forEachArc { from, to, clockwise, _, name in
            let end = gtkArcEnd(from: from, to: to, clockwise: clockwise)
            XCTAssertEqual(cos(end), cos(to), accuracy: 1e-5, name)
            XCTAssertEqual(sin(end), sin(to), accuracy: 1e-5, name)
            XCTAssertLessThan(abs(end - from), 4 * .pi + 0.01, name)
        }
    }

    /// Angles that are equal but for rounding draw nothing, in both directions.
    func testRounding() {
        for clockwise in [false, true] {
            for end in [0.1 + 0.2, 0.3] {
                XCTAssertEqual(gtkArcEnd(from: 0.3, to: end, clockwise: clockwise), 0.3)
                let turned = gtkArcEnd(from: 0.3, to: end + 2 * .pi, clockwise: clockwise)
                XCTAssertEqual(abs(turned - 0.3), 2 * .pi, accuracy: 1e-5)
            }
        }
    }

    // MARK: - Helpers

    private let center = CGPoint(x: 50, y: 50)

    /// The area drawn, in points, and the quarters with something in them.
    private func draw(_ body: (DrawingContext) -> Void) -> (area: Double, quarters: Quarters) {
        let surface = cairo_image_surface_create(CAIRO_FORMAT_A8, 100, 100)!
        defer { cairo_surface_destroy(surface) }
        let cr = cairo_create(surface)!
        defer { cairo_destroy(cr) }
        body(DrawingContext(cr: cr))
        cairo_surface_flush(surface)
        let stride = Int(cairo_image_surface_get_stride(surface))
        guard let data = cairo_image_surface_get_data(surface) else { return (0, []) }
        var sums = [0.0, 0.0, 0.0, 0.0]
        for y in 0..<100 {
            for x in 0..<100 {
                sums[y >= 50 ? (x >= 50 ? 0 : 1) : (x < 50 ? 2 : 3)] += Double(data[y * stride + x]) / 255
            }
        }
        // Not the edge of the quarter beside it.
        let quarters = sums.indices.filter { sums[$0] > 20 }.map { Quarters(rawValue: 1 << $0) }
        return (sums.reduce(0, +), Quarters(quarters))
    }
}
#endif
