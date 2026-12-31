import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// What Compose is told of a `.buttonStyle`.
final class AndroidButtonStyleTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    func testStyles() {
        for style in [ButtonStyleType.automatic, .plain, .bordered, .borderedProminent, .borderless] {
            let bare = style == .plain || style == .borderless
            var ran = 0
            let node = androidRenderView(Button("Go") { ran += 1 }.buttonStyle(style))
            XCTAssertEqual(node.type, "button")
            XCTAssertEqual(node.props["buttonStyle"], style == .automatic ? nil : "\(style)")
            // A bare one's label is a text like any other.
            XCTAssertEqual(node.props["label"], bare ? nil : "Go", "\(style)")
            XCTAssertEqual(node.children.map(\.type), bare ? ["text"] : [], "\(style)")
            androidButtonActions[node.id]?()
            XCTAssertEqual(ran, 1, "\(style)")
        }
    }

    func testAStyleIsForTheButtonsInside() {
        let node = androidRenderView(HStack {
            HStack { Button("a") {}; Button("b") {}.buttonStyle(.bordered) }.buttonStyle(.borderless)
            Button("c") {}
        })
        func buttons(_ node: RenderNode) -> [RenderNode] { node.type == "button" ? [node] : node.children.flatMap(buttons) }
        XCTAssertEqual(buttons(node).map { $0.props["buttonStyle"] }, ["borderless", "bordered", nil])
    }

    func testDisabled() {
        let node = androidRenderView(Button("Go") {}.buttonStyle(.borderless).disabled(true))
        XCTAssertEqual(node.props["enabled"], androidRenderView(Button("Go") {}.disabled(true)).props["enabled"])
    }
}
