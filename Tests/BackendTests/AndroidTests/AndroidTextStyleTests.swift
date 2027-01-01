import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// Text styles, `.hidden()` and `.disabled()` on Android (#534).
final class AndroidTextStyleTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    private func props<V: View>(_ view: V) -> [String: String] {
        let node = androidRenderView(view)
        XCTAssertEqual(node.type, "textStyle")
        XCTAssertEqual(node.children.count, 1)
        return node.props
    }

    private func all(_ node: RenderNode) -> [RenderNode] { [node] + node.children.flatMap(all) }

    func testStyles() {
        let text = Text("a")
        XCTAssertEqual(props(text.bold()), ["weight": "700"])
        XCTAssertEqual(props(text.fontWeight(.light)), ["weight": "300"])
        XCTAssertEqual(props(text.italic()), ["italic": "true"])
        XCTAssertEqual(props(text.underline()), ["underline": "true"])
        XCTAssertEqual(props(text.underline(false)), ["underline": "false"])
        XCTAssertEqual(props(text.strikethrough()), ["strikethrough": "true"])
    }

    /// Bold text is wider than Swift's estimate, so Compose measures it.
    func testAStackInAStyleIsMeasuredByCompose() {
        let stack = VStack { Text("a"); Text("b") }
        XCTAssertNotNil(androidRenderView(stack).layout)
        XCTAssertTrue(all(androidRenderView(stack.bold())).allSatisfy { $0.layout == nil })
    }

    /// A styled or hidden text is still text, which touches the next one.
    func testDefaultSpacing() {
        let node = androidRenderView(VStack { Text("a").bold(); Text("b"); Text("c").hidden(); Text("d") })
        XCTAssertEqual(node.props["gaps"], "0,0,0")
    }

    func testHidden() {
        let node = androidRenderView(Button("b") { }.hidden())
        XCTAssertEqual(node.type, "hidden")
        XCTAssertEqual(node.children.map(\.type), ["button"])
    }

    func testDisabledControls() {
        func enabled<V: View>(_ view: V) -> [String?] {
            all(androidRenderView(view)).filter { $0.type != "vstack" && $0.type != "text" }.map { $0.props["enabled"] }
        }
        let controls = VStack {
            Button("b") { }
            Toggle("t", isOn: .constant(true))
            Slider(value: .constant(0.5))
            TextField("f", text: .constant(""))
            SecureField("s", text: .constant(""))
            TextEditor(text: .constant(""))
        }
        XCTAssertEqual(enabled(controls), Array(repeating: nil, count: 6))
        XCTAssertEqual(enabled(controls.disabled(false)), Array(repeating: nil, count: 6))
        XCTAssertEqual(enabled(controls.disabled(true)), Array(repeating: "false", count: 6))
        XCTAssertEqual(enabled(controls.disabled(false).disabled(true)), Array(repeating: "false", count: 6))
        // Only what it is around.
        XCTAssertEqual(enabled(VStack { Button("a") { }.disabled(true); Button("b") { } }), ["false", nil])
    }

    /// As on macOS (#537): around `.sheet` its content too, inside it not.
    func testDisabledAndASheet() {
        func inSheet<V: View>(_ view: V) -> String? {
            all(androidRenderView(view)).first { $0.type == "sheet" }?.children.first?.props["enabled"]
        }
        let button = Button("b") { }
        XCTAssertEqual(inSheet(Text("a").sheet(isPresented: .constant(true)) { button }.disabled(true)), "false")
        XCTAssertNil(inSheet(Text("a").disabled(true).sheet(isPresented: .constant(true)) { button }))
    }

    /// Of the text styles only a headline isn't regular, as in SwiftUI (#659).
    func testFontWeights() {
        func weight(_ font: Font) -> String? { androidRenderView(Text("Hi").font(font)).props["weight"] }
        XCTAssertEqual(weight(.headline), "600")
        for font in [Font.largeTitle, .title, .title2, .title3, .body, .caption] { XCTAssertEqual(weight(font), "400") }
        XCTAssertEqual(weight(.system(size: 20, weight: .thin)), "200")
        XCTAssertEqual(weight(.system(size: 20, weight: .heavy)), "800")
    }
}
