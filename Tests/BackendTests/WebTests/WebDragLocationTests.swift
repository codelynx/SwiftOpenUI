import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// `.onDrag` on Web reports locations in the dragged element's local space.
final class WebDragLocationTests: XCTestCase {

    func testLocationIsRelativeToTheElement() {
        let v = webDragGestureValue(
            startClient: (650, 70), client: (650, 70), elementOrigin: (620, 40))
        XCTAssertEqual(v.location.x, 30)
        XCTAssertEqual(v.location.y, 30)
        XCTAssertEqual(v.startLocation.x, 30)
        XCTAssertEqual(v.startLocation.y, 30)
    }

    func testStartLocationStaysAtThePointerDownPoint() {
        let v = webDragGestureValue(
            startClient: (650, 70), client: (700, 150), elementOrigin: (620, 40))
        XCTAssertEqual(v.startLocation.x, 30)
        XCTAssertEqual(v.startLocation.y, 30)
        XCTAssertEqual(v.location.x, 80)
        XCTAssertEqual(v.location.y, 110)
    }

    func testTranslationIgnoresTheOrigin() {
        let a = webDragGestureValue(
            startClient: (650, 70), client: (700, 150), elementOrigin: (620, 40))
        let b = webDragGestureValue(
            startClient: (650, 70), client: (700, 150), elementOrigin: (0, 0))
        XCTAssertEqual(a.translation.width, 50)
        XCTAssertEqual(a.translation.height, 80)
        XCTAssertEqual(a.translation.width, b.translation.width)
        XCTAssertEqual(a.translation.height, b.translation.height)
    }
}
