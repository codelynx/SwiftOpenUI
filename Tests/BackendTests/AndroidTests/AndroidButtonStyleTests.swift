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

    /// A link has the same label and style as a button (#631), and still opens.
    func testLinksHaveTheStyle() throws {
        for style in [ButtonStyleType.automatic, .plain, .bordered, .borderedProminent, .borderless] {
            for off in [false, true] {
                func props(_ view: some View) throws -> ([String: String], [String]) {
                    func find(_ node: RenderNode) -> RenderNode? {
                        ["button", "navigationLink"].contains(node.type) ? node : node.children.lazy.compactMap(find).first
                    }
                    let node = try XCTUnwrap(find(androidRenderView(NavigationStack { view.buttonStyle(style).disabled(off) })))
                    return (node.props.filter { $0.key != "title" }, node.children.map(\.type))
                }
                let button = try props(Button("Go") {}), view = try props(Button {} label: { HStack { Circle() } })
                for link in [try props(NavigationLink("Go") { Text("page") }), try props(NavigationLink("Go", value: 1))] {
                    XCTAssertEqual(link.0, button.0, "\(style)"); XCTAssertEqual(link.1, button.1, "\(style)")
                }
                let link = try props(NavigationLink { Text("page") } label: { HStack { Circle() } })
                XCTAssertEqual(link.0, view.0, "\(style)"); XCTAssertEqual(link.1, view.1, "\(style)")
            }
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
