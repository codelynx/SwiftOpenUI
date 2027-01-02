import XCTest
@testable import SwiftOpenUI

final class DragGestureTests: XCTestCase {
    private func value(from start: (Double, Double), to end: (Double, Double)) -> DragGestureValue {
        DragGestureValue(startLocation: (x: start.0, y: start.1), location: (x: end.0, y: end.1),
                         translation: (width: end.0 - start.0, height: end.1 - start.1))
    }

    func testDefaultsAsSwiftUI() {
        let view = Color.blue.gesture(DragGesture())
        XCTAssertEqual(view.minimumDistance, 10)
        XCTAssertNil(view.onChanged)
        XCTAssertNil(view.onEnded)
    }

    func testHandlersGetPoints() {
        var changed: DragGesture.Value?, ended: DragGesture.Value?
        let view = Color.blue.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { changed = $0 }.onEnded { ended = $0 })
        XCTAssertEqual(view.minimumDistance, 0)
        view.onChanged?(value(from: (50, 40), to: (60, 20)))
        XCTAssertEqual(changed?.startLocation.x, 50)
        XCTAssertEqual(changed?.startLocation.y, 40)
        XCTAssertEqual(changed?.location.x, 60)
        XCTAssertEqual(changed?.location.y, 20)
        XCTAssertEqual(changed?.translation.width, 10)
        XCTAssertEqual(changed?.translation.height, -20)
        XCTAssertNil(ended)
        view.onEnded?(value(from: (50, 40), to: (70, 40)))
        XCTAssertEqual(ended?.location.x, 70)
    }

    func testAllHandlersAreCalledInOrder() {
        var calls = ""
        let view = Color.blue.gesture(DragGesture()
            .onChanged { _ in calls += "A" }.onChanged { _ in calls += "B" }
            .onEnded { _ in calls += "C" }.onEnded { _ in calls += "D" })
        view.onChanged?(value(from: (0, 0), to: (0, 0)))
        view.onEnded?(value(from: (0, 0), to: (0, 0)))
        XCTAssertEqual(calls, "ABCD")
    }
}
