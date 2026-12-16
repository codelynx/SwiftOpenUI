import XCTest
@testable import BackendGTK4

final class GTK4PointerTrackingTests: XCTestCase {

    func testCenterNormalizesToHalf() {
        let n = gtkNormalizePointer(x: 50, y: 50, width: 100, height: 100)
        XCTAssertEqual(n?.x ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(n?.y ?? -1, 0.5, accuracy: 1e-9)
    }

    func testYIsFlipped() {
        // GTK origin is top-left; the sink reports y=1 at the top.
        let top = gtkNormalizePointer(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(top?.x ?? -1, 0.0, accuracy: 1e-9)
        XCTAssertEqual(top?.y ?? -1, 1.0, accuracy: 1e-9)

        let bottom = gtkNormalizePointer(x: 100, y: 100, width: 100, height: 100)
        XCTAssertEqual(bottom?.x ?? -1, 1.0, accuracy: 1e-9)
        XCTAssertEqual(bottom?.y ?? -1, 0.0, accuracy: 1e-9)
    }

    func testClampsOutOfBounds() {
        let over = gtkNormalizePointer(x: 150, y: -10, width: 100, height: 100)
        XCTAssertEqual(over?.x ?? -1, 1.0, accuracy: 1e-9) // x past right edge clamps to 1
        XCTAssertEqual(over?.y ?? -1, 1.0, accuracy: 1e-9) // y above top (1 - (-0.1)) clamps to 1

        let under = gtkNormalizePointer(x: -10, y: 150, width: 100, height: 100)
        XCTAssertEqual(under?.x ?? -1, 0.0, accuracy: 1e-9) // x past left edge clamps to 0
        XCTAssertEqual(under?.y ?? -1, 0.0, accuracy: 1e-9) // y below bottom clamps to 0
    }

    func testDegenerateAllocationReturnsNil() {
        XCTAssertNil(gtkNormalizePointer(x: 5, y: 5, width: 0, height: 100))
        XCTAssertNil(gtkNormalizePointer(x: 5, y: 5, width: 100, height: 0))
        XCTAssertNil(gtkNormalizePointer(x: 5, y: 5, width: -1, height: -1))
    }
}
