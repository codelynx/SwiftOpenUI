import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// Taps and long presses: what Compose gets to listen for, and which action
/// each one runs.
final class AndroidGestureTests: XCTestCase {
    private var log: [String] = []

    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
        log = []
    }

    /// `count` (or seconds) and the action of each gesture on `node`.
    private func gestures(_ node: RenderNode, _ prop: String) -> [String: () -> Void] {
        var result: [String: () -> Void] = [:]
        for part in (node.props[prop] ?? "").split(separator: ",") {
            let pair = part.split(separator: ":")
            result[String(pair[0])] = androidButtonActions[Int64(pair[1])!]
        }
        return result
    }

    func testTapAndLongPressOnOneView() {
        let node = androidRenderView(Text("a").onTapGesture { self.log.append("tap") }
            .onTapGesture(count: 2) { self.log.append("double") }
            .onLongPressGesture(minimumDuration: 1) { self.log.append("hold") })
        XCTAssertEqual(node.type, "text")
        let taps = gestures(node, "taps")
        XCTAssertEqual(Set(taps.keys), ["1", "2"])
        taps["1"]?(); taps["2"]?(); gestures(node, "longPress")["1.0"]?()
        XCTAssertEqual(log, ["tap", "double", "hold"])
    }

    func testTheInnerOneWins() {
        let node = androidRenderView(Text("a").onTapGesture { self.log.append("inner") }.onTapGesture { self.log.append("outer") })
        gestures(node, "taps")["1"]?()
        XCTAssertEqual(log, ["inner"])
    }

    /// The gesture used to replace the button's action.
    func testAButtonKeepsItsAction() {
        let node = androidRenderView(Button("b") { self.log.append("button") }.onTapGesture { self.log.append("tap") })
        XCTAssertEqual(node.type, "button")
        androidButtonActions[node.id]?()
        XCTAssertEqual(log, ["button"])
    }

    func testDisabled() {
        let view = Text("a").onTapGesture { }.onLongPressGesture { }
        XCTAssertNil(androidRenderView(view.disabled(true)).props["taps"])
        XCTAssertNil(androidRenderView(view.disabled(true)).props["longPress"])
        XCTAssertNotNil(androidRenderView(view.disabled(false)).props["taps"])
        let drag = Text("a").onDrag(onChanged: { _ in })
        let disabled = androidRenderView(drag.disabled(true))
        XCTAssertNil(disabled.props["onDrag"])
        XCTAssertNil(androidDragHandlers[disabled.id])
        XCTAssertEqual(androidRenderView(drag.disabled(false)).props["onDrag"], "true")
        // One over the disabled view isn't disabled itself.
        XCTAssertEqual(androidRenderView(Text("a").disabled(true).onDrag(onChanged: { _ in })).props["onDrag"], "true")
    }

    /// Each view of a list its own.
    func testOverAList() {
        let node = androidRenderView(HStack { ForEach([1, 2], id: \.self) { Text("a\($0)") }.onTapGesture { } })
        let ids = node.children.compactMap { $0.props["taps"] }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
    }
}
