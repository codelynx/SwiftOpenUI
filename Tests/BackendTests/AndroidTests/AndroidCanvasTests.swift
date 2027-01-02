import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

final class AndroidCanvasTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
    }

    /// The numbers, as `CanvasPlayer.kt` reads them.
    func testDrawing() throws {
        let node = androidRenderView(Canvas { context, size in
            context.setColor(r: 1, g: 0, b: 0)
            context.paint()
            var path = Path()
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            context.stroke(path, with: .color(Color(red: 0, green: 0, blue: 1)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .bevel, dash: [3, 1], dashPhase: 1))
        })
        XCTAssertEqual(node.type, "canvas")
        let draw = try XCTUnwrap(androidCanvasDrawings[node.id])
        XCTAssertEqual(draw(40, 30), [
            3, 0, 1, 0, 0, 1,
            2, 0, 0, 0, 1, 1, /* style */ 2, 1, 2, 1, 2, 3, 1, /* path */ 2, 0, 0, 0, 1, 40, 30,
        ])
    }

    func testGradientAndArc() {
        var path = Path()
        path.addArc(center: CGPoint(x: 5, y: 6), radius: 4, startAngle: 0, endAngle: .pi, clockwise: true)
        path.closeSubpath()
        let red = Color(red: 1, green: 0, blue: 0), blue = Color(red: 0, green: 0, blue: 1)
        let paint = Shading.conicGradient(Gradient(colors: [red, blue]), center: CGPoint(x: 5, y: 6), angle: .degrees(90)).paint
        XCTAssertEqual(androidEncode([.fill(path.elements, paint)]), [
            1, 2, 5, 6, 90, 2, 0, 1, 0, 0, 1, 1, 0, 0, 1, 1, /* path */ 2, 3, 5, 6, 4, 0, -180, 5,
        ])
    }

    /// Only the drawing changed: the JSON still says so.
    func testEachRenderDrawsAnew() {
        func json() -> String {
            androidBeginRenderPass()
            return renderNodeToJSON(androidRenderView(Canvas { _, _ in }))
        }
        XCTAssertNotEqual(json(), json())
    }

    /// A canvas with its own size is in a frame of it.
    func testFixedSize() throws {
        var drawn: [Int] = []
        let node = androidRenderView(Canvas(width: 40, height: 30) { _, width, height in drawn = [width, height] })
        XCTAssertEqual(node.type, "frame")
        XCTAssertEqual(node.props["width"], "40.0")
        let canvas = try XCTUnwrap(node.children.first)
        XCTAssertEqual(canvas.type, "canvas")
        _ = androidCanvasDrawings[canvas.id]?(40, 30)
        XCTAssertEqual(drawn, [40, 30])
    }
}
