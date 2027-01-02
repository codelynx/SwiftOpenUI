import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// The way from a node's drags to the core's rules, which have their own
/// tests (`DragPressTests`).
final class AndroidDragTests: XCTestCase {
    private var log: [String] = []

    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        AndroidDrag.cancel()
    }

    private func view(_ name: String, distance: Double = 0, around content: some View = Text("a")) -> some View {
        content.onDrag(minimumDistance: distance,
                       onChanged: { self.log.append("\(name) \($0.location.x),\($0.location.y)") },
                       onEnded: { self.log.append("\(name) end \($0.translation.width)") })
    }

    private func drags(_ node: RenderNode) -> [Int64] {
        (node.props["drags"] ?? "").split(separator: ",").compactMap { Int64($0) }
    }

    private func press(_ ids: [Int64], hasClickInside: Bool = false) {
        for (index, id) in ids.enumerated() {
            AndroidDrag.add(id, isFirst: index == 0, at: (30, 30), origin: (10, 10), hasClickInside: hasClickInside)
        }
    }

    /// Nothing but the nesting tells these two apart.
    func testTwoDragsOfOneType() {
        let inner = AnyView(view("in", around: AnyView(Text("a"))))
        let ids = drags(androidRenderView(view("out", around: inner)))
        XCTAssertEqual(Set(ids).count, 2)
        press(ids)
        AndroidDrag.release(at: (31, 30))
        XCTAssertEqual(log, ["in 20.0,20.0", "in end 1.0"])
    }

    func testDragOnItsContentsNode() {
        let node = androidRenderView(view("a"))
        XCTAssertEqual(node.type, "text")
        press(drags(node))
        XCTAssertTrue(AndroidDrag.tookPress)
        AndroidDrag.move(to: (35, 30))
        AndroidDrag.release(at: (37, 30))
        XCTAssertTrue(AndroidDrag.tookPress)
        XCTAssertNil(AndroidDrag.press)
        XCTAssertEqual(log, ["a 20.0,20.0", "a 25.0,20.0", "a end 7.0"])
    }

    /// Two on one view: the inner one first.
    func testTwoDrags() {
        let ids = drags(androidRenderView(view("outer", around: view("inner"))))
        XCTAssertEqual(ids.count, 2)
        press(ids)
        XCTAssertEqual(log, ["inner 20.0,20.0"])
    }

    /// The view rendered anew in the middle of a drag gets the rest of it.
    func testRebuildDuringADrag() {
        press(drags(androidRenderView(view("old"))))
        androidBeginRenderPass()
        _ = androidRenderView(view("new"))
        AndroidDrag.move(to: (31, 30))
        XCTAssertEqual(log, ["old 20.0,20.0", "new 21.0,20.0"])
    }

    /// A tap inside keeps its click until the finger has moved.
    func testTapInside() {
        press(drags(androidRenderView(view("a", around: Text("a").onTapGesture { }))))
        XCTAssertFalse(AndroidDrag.tookPress)
        AndroidDrag.release(at: (31, 30))
        XCTAssertFalse(AndroidDrag.tookPress)
        XCTAssertEqual(log, [])
    }

    func testCancel() {
        press(drags(androidRenderView(view("a"))))
        AndroidDrag.cancel()
        AndroidDrag.move(to: (50, 30))
        AndroidDrag.release(at: (50, 30))
        XCTAssertFalse(AndroidDrag.tookPress)
        XCTAssertEqual(log, ["a 20.0,20.0"])
    }

    func testScrolling() {
        press(drags(androidRenderView(view("a", distance: 10))))
        XCTAssertTrue(AndroidDrag.holdsScrolling)
        press(drags(androidRenderView(view("a", distance: 30))))
        XCTAssertFalse(AndroidDrag.holdsScrolling)
    }
}
