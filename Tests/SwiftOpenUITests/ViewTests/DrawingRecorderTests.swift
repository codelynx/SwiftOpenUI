import XCTest
import Foundation
@testable import SwiftOpenUI

final class DrawingRecorderTests: XCTestCase {
    private let recorder = DrawingRecorder()
    private let red = ShadingPaint.color(Color(red: 1, green: 0, blue: 0))

    private func check(_ expected: [DrawingCommand], last: Bool = false, line: UInt = #line) {
        let commands = last ? recorder.commands.suffix(1) : recorder.commands[...]
        XCTAssertEqual(commands.map { "\($0)" }, expected.map { "\($0)" }, line: line)
    }

    private func line(_ x: Double) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: x, y: 0))
        return path
    }

    /// A stroke or fill uses up the current path.
    func testCurrentPath() {
        recorder.setColor(r: 1, g: 0, b: 0)
        recorder.setLineWidth(3)
        recorder.moveTo(x: 0, y: 0)
        recorder.lineTo(x: 5, y: 0)
        recorder.stroke()
        recorder.stroke()
        recorder.rectangle(x: 0, y: 0, width: 2, height: 2)
        recorder.fill()
        check([
            .stroke(line(5).elements, red, StrokeStyle(lineWidth: 3)),
            .fill(Path(CGRect(x: 0, y: 0, width: 2, height: 2)).elements, red),
        ])
    }

    /// A path's shading and style stay for the next calls, its dash doesn't.
    func testPathStyleStays() {
        recorder.stroke(line(5), with: .color(Color(red: 1, green: 0, blue: 0)),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [2, 1], dashPhase: 1))
        recorder.moveTo(x: 0, y: 0)
        recorder.lineTo(x: 7, y: 0)
        recorder.stroke()
        check([.stroke(line(7).elements, red, StrokeStyle(lineWidth: 4, lineCap: .round))], last: true)
    }

    func testSaveAndRestore() {
        recorder.setColor(r: 1, g: 0, b: 0)
        recorder.save()
        recorder.scale(x: 2, y: 2)
        recorder.setColor(r: 0, g: 1, b: 0)
        recorder.restore()
        // One too many.
        recorder.restore()
        recorder.paint()
        check([.save, .scale(x: 2, y: 2), .restore, .paint(red)])
    }

    func testNothingToDraw() {
        recorder.fill(line(5), with: .linearGradient(Gradient(stops: []), startPoint: .zero, endPoint: .zero))
        recorder.stroke(line(5), with: .color(.red), style: StrokeStyle(lineWidth: 0))
        recorder.fill(Path(), with: .color(.red))
        check([])
    }

    func testGradient() {
        let shading = Shading.conicGradient(Gradient(colors: [.red, .blue]), center: .zero, angle: .degrees(90))
        recorder.fill(line(5), with: shading)
        check([.fill(line(5).elements, shading.paint)])
    }

    func testArcSweep() {
        func sweep(_ a: Double, _ b: Double, _ cw: Bool) -> Double {
            PathElement.arcSweep(from: a * .pi / 180, to: b * .pi / 180, clockwise: cw) * 180 / .pi
        }
        XCTAssertEqual(sweep(0, 540, false), 360, accuracy: 1e-6)
        XCTAssertEqual(sweep(0, 540, true), -180, accuracy: 1e-6)
        XCTAssertEqual(sweep(30, 390, true), -360, accuracy: 1e-6)
        XCTAssertEqual(sweep(0, 90, true), -270, accuracy: 1e-6)
        XCTAssertEqual(sweep(0, 0, true), 0)
        // A turn or more in the direction asked is a full circle, also
        // clockwise (#696, measured in SwiftUI); else the rest counts.
        XCTAssertEqual(sweep(0, -540, false), 180, accuracy: 1e-6, "0 → -540: the lower half")
        XCTAssertEqual(sweep(0, -540, true), -360, accuracy: 1e-6, "0 → -540 clockwise: full")
        XCTAssertEqual(sweep(540, 0, false), 180, accuracy: 1e-6, "540 → 0: the upper half")
        XCTAssertEqual(sweep(540, 0, true), -360, accuracy: 1e-6, "540 → 0 clockwise: full")
        XCTAssertEqual(sweep(0, -450, false), 270, accuracy: 1e-6, "0 → -450: three quarters")
        XCTAssertEqual(sweep(0, -450, true), -360, accuracy: 1e-6, "0 → -450 clockwise: full")
        XCTAssertEqual(sweep(0, 450, false), 360, accuracy: 1e-6, "0 → 450: full")
        XCTAssertEqual(sweep(0, 450, true), -270, accuracy: 1e-6, "0 → 450 clockwise: three quarters")
        XCTAssertEqual(sweep(0, -720, false), 360, accuracy: 1e-6, "0 → -720: full")
        XCTAssertEqual(sweep(0, -720, true), -360, accuracy: 1e-6, "0 → -720 clockwise: full")
    }
}
