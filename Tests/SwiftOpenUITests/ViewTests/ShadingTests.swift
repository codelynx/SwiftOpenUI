import XCTest
@testable import SwiftOpenUI

/// What a Canvas gradient paints. The expected colors were measured in
/// SwiftUI (docs/proposals/canvas-gradients-drag-gesture.md).
final class ShadingTests: XCTestCase {
    private let red = Color(red: 1, green: 0, blue: 0)
    private let green = Color(red: 0, green: 1, blue: 0)
    private let blue = Color(red: 0, green: 0, blue: 1)
    private let start = CGPoint.zero, end = CGPoint(x: 100, y: 0)

    private func linear(_ stops: [(Color, Double)]) -> ShadingPaint {
        Shading.linearGradient(Gradient(stops: stops.map { .init(color: $0.0, location: $0.1) }),
                               startPoint: start, endPoint: end).paint
    }

    private func stops(_ stops: [(Color, Double)]) -> [Gradient.Stop] {
        guard case .linearGradient(let result, _, _) = linear(stops) else {
            XCTFail("not a linear gradient")
            return []
        }
        return result
    }

    private func assertColor(_ paint: ShadingPaint, _ expected: Color, line: UInt = #line) {
        guard case .color(let color) = paint else { return XCTFail("not a color", line: line) }
        XCTAssertEqual(color, expected, line: line)
    }

    private func assertNothing(_ paint: ShadingPaint, line: UInt = #line) {
        guard case .nothing = paint else { return XCTFail("paints something", line: line) }
    }

    /// The color at `x`, as a backend blends: without the alpha applied.
    /// Red, green and blue have the alpha applied, as the measured ones.
    private func painted(_ stops: [Gradient.Stop], at x: Double) -> [Double] {
        let next = stops.firstIndex { $0.location > x } ?? stops.count
        let from = stops[max(next - 1, 0)], to = stops[min(next, stops.count - 1)]
        let length = to.location - from.location
        let t = length > 0 ? (x - from.location) / length : 0
        func mix(_ part: KeyPath<Color, Double>) -> Double {
            from.color[keyPath: part] + (to.color[keyPath: part] - from.color[keyPath: part]) * t
        }
        let alpha = mix(\.alpha)
        return [mix(\.red) * alpha, mix(\.green) * alpha, mix(\.blue) * alpha, alpha].map { $0 * 255 }
    }

    private func assertPainted(_ stops: [Gradient.Stop], at x: Double, _ expected: [Double],
                               accuracy: Double = 3, line: UInt = #line) {
        for (value, other) in zip(painted(stops, at: x), expected) {
            XCTAssertEqual(value, other, accuracy: accuracy, "at \(x)", line: line)
        }
    }

    func testColorIsPaintedAsIs() {
        assertColor(Shading.color(red).paint, red)
    }

    func testLinearKeepsPointsAndStops() {
        guard case .linearGradient(let stops, let from, let to) = linear([(red, 0), (blue, 1)]) else {
            return XCTFail("not a linear gradient")
        }
        XCTAssertEqual(stops, [.init(color: red, location: 0), .init(color: blue, location: 1)])
        XCTAssertEqual([from.x, from.y, to.x, to.y], [0, 0, 100, 0])
    }

    func testConicAngleIsInRadians() {
        let paint = Shading.conicGradient(Gradient(colors: [red, blue]), center: end, angle: .degrees(-90)).paint
        guard case .conicGradient(let stops, let center, let angle) = paint else { return XCTFail() }
        XCTAssertEqual(stops.count, 2)
        XCTAssertEqual([center.x, center.y], [100, 0])
        XCTAssertEqual(angle, -.pi / 2, accuracy: 1e-9)
    }

    func testNoStopsPaintNothingAndOnePaintsItsColor() {
        assertNothing(linear([]))
        assertColor(linear([(green, 0.5)]), green)
        assertNothing(Shading.conicGradient(Gradient(colors: []), center: start).paint)
    }

    func testSamePointPaintsTheLastColor() {
        let shading = Shading.linearGradient(Gradient(colors: [red, blue]), startPoint: end, endPoint: end)
        assertColor(shading.paint, blue)
    }

    func testStopsAreSorted() {
        XCTAssertEqual(stops([(red, 1), (blue, 0)]),
                       [.init(color: blue, location: 0), .init(color: red, location: 1)])
    }

    func testHardEdgeKeepsItsOrder() {
        let result = stops([(red, 0.3), (blue, 0.3), (green, 0.8)])
        XCTAssertEqual(result.map(\.color), [red, blue, green])
        XCTAssertEqual(result.map(\.location), [0.3, 0.3, 0.8])
    }

    func testStopsOutsideAreCut() {
        let both = stops([(red, -0.5), (blue, 1.5)])
        XCTAssertEqual(both.map(\.location), [0, 1])
        assertPainted(both, at: 0, [191, 0, 64, 255])
        assertPainted(both, at: 1, [64, 0, 191, 255])

        XCTAssertEqual(stops([(red, 2), (blue, 3)]).map(\.color), [red, red])
        XCTAssertEqual(stops([(red, -3), (blue, -2)]).map(\.color), [blue, blue])

        let middle = stops([(red, -1), (green, 0.5), (blue, 2)])
        XCTAssertEqual(middle.map(\.location), [0, 0.5, 1])
        assertPainted(middle, at: 0.25, [41, 213, 0, 255])
    }

    func testFadingToClearKeepsTheColor() {
        let result = stops([(red, 0), (blue.opacity(0), 1)])
        XCTAssertEqual(result.count, 2)
        assertPainted(result, at: 0.5, [126, 0, 0, 126])
        // Through clear: each side keeps its own color.
        let through = stops([(red, 0), (.clear, 0.5), (blue, 1)])
        assertPainted(through, at: 0.25, [127, 0, 0, 127], accuracy: 1)
        assertPainted(through, at: 0.75, [0, 0, 127, 127], accuracy: 1)
    }

    func testChangingColorAndAlphaBlendsAsSwiftUI() {
        let result = stops([(red, 0), (blue.opacity(0.2), 1)])
        XCTAssertEqual(result.count, 17)
        assertPainted(result, at: 0.255, [190, 0, 14, 203])
        assertPainted(result, at: 0.505, [126, 0, 26, 152])
        assertPainted(result, at: 0.755, [62, 0, 39, 101])
        for step in 0...1000 {
            let t = Double(step) / 1000
            assertPainted(result, at: t, [255 * (1 - t), 0, 51 * t, 255 - 204 * t], accuracy: 1)
        }
    }

    func testOneColorChangingAlphaNeedsNoMoreStops() {
        XCTAssertEqual(stops([(.black.opacity(0.1), 0), (.black, 1)]).count, 2)
    }

    func testColorComponentsOfAGradientAreItsFirstStops() {
        let shading = Shading.linearGradient(
            Gradient(stops: [.init(color: blue, location: 1), .init(color: red, location: 0)]),
            startPoint: start, endPoint: end)
        XCTAssertEqual(shading.colorComponents.r, 1)
        XCTAssertEqual(Shading.conicGradient(Gradient(colors: []), center: start).colorComponents.a, 0)
    }
}
