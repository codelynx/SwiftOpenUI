import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// A press and the drags it becomes. What is called when was measured in
/// SwiftUI (docs/proposals/canvas-gradients-drag-gesture.md).
final class WebDragPressTests: XCTestCase {
    private var calls: [String] = []

    override func setUp() { calls = [] }

    private func handlers(_ name: String) -> WebDragHandlers {
        WebDragHandlers(
            onChanged: { self.calls.append("\(name)changed \(Int($0.translation.width))") },
            onEnded: { self.calls.append("\(name)ended \(Int($0.translation.width))") })
    }

    private func press(_ drags: (name: String, distance: Double, click: Bool)...) -> WebDragPress {
        let press = WebDragPress(start: (50, 50))
        for drag in drags {
            press.add(.init(minimumDistance: drag.distance, hasClickInside: drag.click,
                            origin: (0, 0), handlers: handlers(drag.name)))
        }
        return press
    }

    /// Move right by each of `steps`, and release at the last.
    private func drag(_ press: WebDragPress, _ steps: Double...) -> Bool {
        for step in steps { press.move(to: (50 + step, 50)) }
        return press.release(at: (50 + (steps.last ?? 0), 50))
    }

    func testDistanceZeroBeginsWithThePress() {
        let press = press(("", 0, false))
        XCTAssertEqual(calls, ["changed 0"])
        XCTAssertTrue(press.release(at: (50, 50)))
        XCTAssertEqual(calls, ["changed 0", "ended 0"])
    }

    func testBeginsAtTheDistanceAndGoesOnBelowIt() {
        XCTAssertTrue(drag(press(("", 10, false)), 5, 9, 10, 1))
        XCTAssertEqual(calls, ["changed 10", "changed 1", "ended 1"])
    }

    func testReleaseBeforeTheDistanceIsAClick() {
        XCTAssertFalse(drag(press(("", 10, false)), 9))
        XCTAssertEqual(calls, [])
    }

    func testFarEnoughOnlyWithTheReleaseCallsOnlyOnEnded() {
        XCTAssertTrue(press(("", 10, false)).release(at: (80, 50)))
        XCTAssertEqual(calls, ["ended 30"])
    }

    func testClickInsideKeepsAClick() {
        XCTAssertFalse(drag(press(("", 0, true)), 4))
        XCTAssertEqual(calls, [])
    }

    func testDragFromAClickInside() {
        XCTAssertTrue(drag(press(("", 0, true)), 2, 25))
        XCTAssertEqual(calls, ["changed 0", "changed 25", "ended 25"])
    }

    func testInnerDragGoesFirst() {
        XCTAssertTrue(drag(press(("in ", 0, false), ("out ", 0, false)), 25))
        XCTAssertEqual(calls, ["in changed 0", "in changed 25", "in ended 25"])
        calls = []
        XCTAssertTrue(drag(press(("in ", 10, false), ("out ", 0, false)), 2, 25))
        XCTAssertEqual(calls, ["in changed 25", "in ended 25"])
    }

    func testOuterDragGetsWhatTheInnerLeaves() {
        XCTAssertTrue(drag(press(("in ", 10, false), ("out ", 0, false))))
        XCTAssertEqual(calls, ["out changed 0", "out ended 0"])
    }

    func testRenderedAgainCallsTheNewHandlers() {
        let lifecycle = WebLifecycle()
        func place(_ index: Int) -> WebDragPlace {
            WebDragPlace(lifecycle: lifecycle, identity: ViewIdentity(path: ViewPath([.child(index)]), type: Int.self))
        }
        let press = WebDragPress(start: (50, 50))
        press.add(.init(minimumDistance: 0, origin: (0, 0), place: place(1), handlers: handlers("old ")))
        press.update(place(2), with: handlers("other "))
        press.update(WebDragPlace(lifecycle: WebLifecycle(), identity: place(1).identity), with: handlers("other "))
        press.move(to: (60, 50))
        press.update(place(1), with: handlers("new "))
        XCTAssertTrue(drag(press, 20))
        XCTAssertEqual(calls, ["old changed 0", "old changed 10", "new changed 20", "new ended 20"])
    }
}
