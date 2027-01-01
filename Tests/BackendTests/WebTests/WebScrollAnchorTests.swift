import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Where `scrollTo(_:anchor:)` scrolls to, as measured in SwiftUI on macOS
/// (#705): 200 points visible, rows of 40.
final class WebScrollAnchorTests: XCTestCase {
    private func offset(_ from: Double, _ start: Double, _ length: Double = 40, _ anchor: Double? = nil) -> Double {
        webScrollOffset(from: from, viewport: 200, to: start, length: length, anchor: anchor)
    }

    func testWithoutAnchorItMovesAsLittleAsNeeded() {
        XCTAssertEqual(offset(0, 80), 0)
        XCTAssertEqual(offset(0, 800), 640)
        XCTAssertEqual(offset(1000, 80), 80)
        XCTAssertEqual(offset(1000, 1040), 1000)
        XCTAssertEqual(offset(1800, 1040), 1040)
    }

    func testAViewLargerThanTheVisibleArea() {
        XCTAssertEqual(offset(0, 500, 300), 500)
        XCTAssertEqual(offset(550, 500, 300), 550)
        XCTAssertEqual(offset(1000, 500, 300), 600)
    }

    func testAnchor() {
        for from in [0.0, 1000, 1800] {
            XCTAssertEqual(offset(from, 800, 40, 0), 800)
            XCTAssertEqual(offset(from, 800, 40, 0.25), 760)
            XCTAssertEqual(offset(from, 800, 40, 0.5), 720)
            XCTAssertEqual(offset(from, 800, 40, 1), 640)
            XCTAssertEqual(offset(from, 500, 300, 0.5), 550)
        }
    }
}
