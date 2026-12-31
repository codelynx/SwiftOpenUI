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

    /// A row of them is laid out like a row of texts, and is as wide.
    func testRowOfBareButtons() {
        func row(_ view: some View) -> [String: Double]? { androidRenderView(HStack { view; Text("b") }).layout }
        let texts = row(Text("some title"))
        XCTAssertNotNil(texts)
        for style in [ButtonStyleType.plain, .borderless] {
            XCTAssertEqual(row(Button("some title") {}.buttonStyle(style)), texts, "\(style)")
            XCTAssertNil(row(Button {} label: { HStack { Text("a") } }.buttonStyle(style)), "\(style)")
        }
    }

    /// Shapes get their color from Swift: dimmed, unless one was set.
    func testShapesInABorderlessButton() {
        func alpha(_ view: some View) -> String? {
            var node = androidRenderView(view)
            while node.type != "filledShape", let child = node.children.first { node = child }
            return node.props["a"]
        }
        let button = Button {} label: { Circle() }.buttonStyle(.borderless)
        XCTAssertEqual(alpha(button), "0.5")
        XCTAssertEqual(alpha(button.disabled(true)), "0.25")
        XCTAssertEqual(alpha(button.foregroundColor(.red)), "1.0")
        XCTAssertEqual(alpha(Button {} label: { Circle() }.buttonStyle(.plain)), "1.0")
    }

    func testDisabled() {
        let node = androidRenderView(Button("Go") {}.buttonStyle(.borderless).disabled(true))
        XCTAssertEqual(node.props["enabled"], androidRenderView(Button("Go") {}.disabled(true)).props["enabled"])
    }
}
