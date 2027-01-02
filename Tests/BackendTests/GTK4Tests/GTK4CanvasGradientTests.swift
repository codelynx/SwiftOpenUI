import XCTest
import CGTK
@testable import SwiftOpenUI
@testable import BackendGTK4

/// Gradients in Canvas, at the pixels measured in SwiftUI
/// (docs/proposals/canvas-gradients-drag-gesture.md), within 3 of 255, at
/// scale 1 and 2.
final class GTK4CanvasGradientTests: XCTestCase {
    private let red = Color(red: 1, green: 0, blue: 0)
    private let blue = Color(red: 0, green: 0, blue: 1)
    private let square = Path(CGRect(x: 0, y: 0, width: 100, height: 100))
    private var turn: Gradient {
        Gradient(stops: [.init(color: red, location: 0), .init(color: Color(red: 0, green: 1, blue: 0), location: 0.5),
                         .init(color: blue, location: 1)])
    }
    private var middle: Shading {
        .linearGradient(Gradient(colors: [red, blue]), startPoint: CGPoint(x: 25, y: 50), endPoint: CGPoint(x: 75, y: 50))
    }

    func testLinear() {
        for scale in [1, 2] {
            let image = Drawn(scale: scale) { $0.fill(self.square, with: self.middle) }
            for (x, rgb) in [(2, [255, 0, 1]), (26, [247, 0, 7]), (50, [124, 0, 130]), (73, [8, 0, 248]), (97, [0, 0, 255])] {
                image.check(x, 50, rgb + [255], "linear at \(scale)x")
            }
        }
    }

    func testConic() {
        for scale in [1, 2] {
            let image = Drawn(scale: scale) {
                $0.fill(self.square, with: .conicGradient(self.turn, center: CGPoint(x: 50, y: 50)))
            }
            for (x, y, rgb) in [(95, 51, [252, 3, 0]), (50, 95, [128, 126, 0]), (4, 50, [1, 254, 0]),
                                (50, 4, [0, 127, 129]), (95, 48, [0, 4, 252])] {
                image.check(x, y, rgb + [255], "conic at \(scale)x")
            }
            // At 1/8, 3/8, 5/8 and 7/8 of the turn.
            for (x, y, rgb) in [(85, 85, [191, 64, 0]), (14, 85, [64, 191, 0]), (14, 14, [0, 191, 64]), (85, 14, [0, 64, 191])] {
                image.check(x, y, rgb + [255], "conic at \(scale)x")
            }
        }
    }

    /// Angle -90 starts at the top, clockwise.
    func testConicAngle() {
        let image = Drawn(scale: 1) {
            $0.fill(self.square, with: .conicGradient(self.turn, center: CGPoint(x: 50, y: 50), angle: .degrees(-90)))
        }
        image.check(51, 4, [252, 3, 0, 255], "just after the start, at the top")
        image.check(95, 50, [128, 126, 0, 255], "a quarter on, at the right")
    }

    /// Every pixel has its color: no gaps or lines between the sectors, and
    /// each neighbor on a circle is close to the next.
    func testConicHasNoSeams() {
        for scale in [1, 2] {
            let image = Drawn(scale: scale) {
                $0.fill(self.square, with: .conicGradient(self.turn, center: CGPoint(x: 50, y: 50)))
            }
            for y in 0..<(100 * scale) {
                for x in 0..<(100 * scale) {
                    let pixel = image.pixel(x, y)
                    let dx = (Double(x) + 0.5) / Double(scale) - 50, dy = (Double(y) + 0.5) / Double(scale) - 50
                    var t = atan2(dy, dx) / (2 * .pi)
                    if t < 0 { t += 1 }
                    guard hypot(dx, dy) > 15, t > 0.01, t < 0.99 else {
                        XCTAssertEqual(pixel[3], 255, "a gap at \(x), \(y)")
                        continue
                    }
                    let expected = t < 0.5 ? [1 - 2 * t, 2 * t, 0] : [0, 2 - 2 * t, 2 * t - 1]
                    let isRight = zip(pixel, expected.map { Int(($0 * 255).rounded()) } + [255]).allSatisfy { abs($0 - $1) <= 4 }
                    XCTAssertTrue(isRight, "\(pixel) at \(x), \(y), \(scale)x")
                    if !isRight { return }
                }
            }
        }
    }

    /// Two stops at one location.
    func testConicHardEdge() {
        let stops: [Gradient.Stop] = [.init(color: red, location: 0), .init(color: red, location: 0.5),
                                      .init(color: blue, location: 0.5), .init(color: blue, location: 1)]
        let image = Drawn(scale: 2) {
            $0.fill(self.square, with: .conicGradient(Gradient(stops: stops), center: CGPoint(x: 50, y: 50)))
        }
        image.check(20, 52, [255, 0, 0, 255], "before the edge")
        image.check(20, 47, [0, 0, 255, 255], "after the edge")
    }

    /// The first and last colors go on outside the stops.
    func testStopsInside0And1() {
        let stops: [Gradient.Stop] = [.init(color: red, location: 0.4), .init(color: blue, location: 0.6)]
        let image = Drawn(scale: 1) {
            $0.fill(self.square, with: .conicGradient(Gradient(stops: stops), center: CGPoint(x: 50, y: 50)))
        }
        image.check(50, 95, [255, 0, 0, 255], "a quarter on")
        image.check(50, 4, [0, 0, 255, 255], "three quarters on")
    }

    /// Colors blend with their alpha applied.
    func testTransparency() {
        for scale in [1, 2] {
            let image = Drawn(scale: scale) {
                $0.fill(self.square, with: .linearGradient(
                    Gradient(colors: [self.red, self.blue.opacity(0.2)]), startPoint: .zero, endPoint: CGPoint(x: 100, y: 0)))
            }
            image.check(25, 50, [190, 0, 14, 203], "at \(scale)x")
            image.check(50, 50, [126, 0, 26, 152], "at \(scale)x")
            image.check(75, 50, [62, 0, 39, 101], "at \(scale)x")
        }
    }

    func testGradientsFollowTheScale() {
        let image = Drawn(scale: 1, width: 200) {
            $0.scale(x: 2, y: 1)
            $0.fill(self.square, with: self.middle)
        }
        image.check(100, 50, [124, 0, 130, 255], "the middle")
        image.check(52, 50, [247, 0, 7, 255], "just after the start")
        let conic = Drawn(scale: 1, width: 200) {
            $0.scale(x: 2, y: 1)
            $0.fill(self.square, with: .conicGradient(self.turn, center: CGPoint(x: 50, y: 50)))
        }
        conic.check(8, 50, [1, 254, 0, 255], "the left, halfway round")
        conic.check(190, 51, [252, 3, 0, 255], "the right, at the start")
    }

    func testStroke() {
        let ring = Path(ellipseIn: CGRect(x: 10, y: 10, width: 80, height: 80))
        let image = Drawn(scale: 2) {
            $0.stroke(ring, with: .conicGradient(self.turn, center: CGPoint(x: 50, y: 50)), lineWidth: 12)
        }
        image.check(50, 92, [128, 126, 0, 255], "the outer part of the line, a quarter on")
        image.check(50, 50, [0, 0, 0, 0], "inside the ring")
        image.check(50, 98, [0, 0, 0, 0], "outside the ring")
    }

    /// Nothing, and the path doesn't stay for the next one.
    func testNoStopsDrawNothing() {
        let image = Drawn(scale: 1) {
            $0.fill(self.square, with: .linearGradient(Gradient(stops: []), startPoint: .zero, endPoint: CGPoint(x: 100, y: 0)))
            $0.stroke(self.square, with: .conicGradient(Gradient(stops: []), center: .zero), lineWidth: 300)
            $0.fill(Path(CGRect(x: 0, y: 0, width: 10, height: 10)), with: .color(self.red))
        }
        image.check(5, 5, [255, 0, 0, 255], "the last one")
        image.check(50, 50, [0, 0, 0, 0], "nothing")
    }
}

/// A `width` x 100 point canvas drawn at `scale` into a transparent image.
private final class Drawn {
    private let scale: Int
    private let surface: OpaquePointer

    init(scale: Int, width: Int = 100, _ draw: (DrawingContext) -> Void) {
        self.scale = scale
        surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, gint(width * scale), gint(100 * scale))
        let cr = cairo_create(surface)!
        cairo_scale(cr, Double(scale), Double(scale))
        draw(DrawingContext(cr: cr))
        XCTAssertEqual(cairo_status(cr), CAIRO_STATUS_SUCCESS)
        cairo_destroy(cr)
        cairo_surface_flush(surface)
    }

    deinit { cairo_surface_destroy(surface) }

    /// Premultiplied RGBA of a pixel.
    func pixel(_ x: Int, _ y: Int) -> [Int] {
        let row = cairo_image_surface_get_data(surface)! + y * Int(cairo_image_surface_get_stride(surface))
        let value = UnsafeRawPointer(row).load(fromByteOffset: 4 * x, as: UInt32.self)
        return [16, 8, 0, 24].map { Int(value >> UInt32($0)) & 0xFF }
    }

    /// The mean of the pixels that cover the square of point (x, y).
    func check(_ x: Int, _ y: Int, _ expected: [Int], _ message: String, line: UInt = #line) {
        var sum = [0, 0, 0, 0]
        for dy in 0..<scale { for dx in 0..<scale {
            for (i, v) in pixel(x * scale + dx, y * scale + dy).enumerated() { sum[i] += v }
        } }
        let actual = sum.map { Int((Double($0) / Double(scale * scale)).rounded()) }
        XCTAssertTrue(zip(actual, expected).allSatisfy { abs($0 - $1) <= 3 },
                      "\(message), at \(x), \(y): \(actual), expected \(expected)", line: line)
    }
}
