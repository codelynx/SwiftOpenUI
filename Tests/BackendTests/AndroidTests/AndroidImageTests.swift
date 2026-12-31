import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// Image, Label and Picker: what Compose gets to draw, and what picking does.
final class AndroidImageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    func testSymbols() {
        func symbol(_ image: SwiftOpenUI.Image) -> [String?] {
            let node = androidRenderView(image)
            return [node.type, node.props["name"], node.props["filled"], node.props["label"]]
        }
        XCTAssertEqual(symbol(Image(systemName: "heart")), ["symbol", "favorite_border", "false", "heart"])
        XCTAssertEqual(symbol(Image(systemName: "heart.fill")), ["symbol", "favorite", "true", "heart.fill"])
        XCTAssertEqual(symbol(Image(systemName: "no.such.fill")), ["symbol", "help_outline", "false", "no.such.fill"])
        XCTAssertEqual(symbol(Image(material: "search")), ["symbol", "search", "false", "search"])
    }

    /// 16, 20 and 26 at a 14 point font; the image's own scale wins.
    func testScale() {
        func em(_ node: RenderNode) -> Double { (Double(node.props["emScale"] ?? "") ?? 0) * 14 }
        let star = Image(systemName: "star")
        XCTAssertEqual(em(androidRenderView(star)), 20, accuracy: 0.001)
        XCTAssertEqual(em(androidRenderView(star.imageScale(.small))), 16, accuracy: 0.001)
        let row = androidRenderView(HStack { star; star.imageScale(.small) }.imageScale(.large))
        XCTAssertEqual(row.children.map(em), [26, 16])
    }

    func testFiles() {
        let image = Image(filePath: "/tmp/a.png")
        XCTAssertEqual(androidRenderView(image).props, ["path": "/tmp/a.png"])
        XCTAssertEqual(androidRenderView(image.scaledToFit()).props, ["path": "/tmp/a.png"])
        XCTAssertEqual(androidRenderView(image.resizable().scaledToFit()).props,
                       ["path": "/tmp/a.png", "resizable": "true", "contentMode": "fit"])
        XCTAssertEqual(androidRenderView(image.resizable().aspectRatio(2, contentMode: .fill)).props,
                       ["path": "/tmp/a.png", "resizable": "true", "contentMode": "fill", "ratio": "2.0"])
    }

    func testLabel() {
        let node = androidRenderView(Label("Star", systemImage: "star"))
        XCTAssertEqual(node.type, "label")
        XCTAssertEqual(node.children.map(\.type), ["symbol", "text"])
        XCTAssertEqual(node.children.last?.props["content"], "Star")
        XCTAssertEqual(androidRenderView(Label("File", image: "a.png")).children.map(\.type), ["frame", "text"])
    }

    func testPicker() {
        var picked = "b"
        let selection = Binding(get: { picked }, set: { picked = $0 })
        func node(_ style: PickerStyle) -> RenderNode {
            androidRenderView(Picker("Pick", selection: selection) {
                ForEach(["a", "b", "c"], id: \.self) { Text($0.uppercased()).tag($0) }
            }.pickerStyle(style))
        }
        let menu = node(.automatic)
        XCTAssertEqual(menu.props, ["label": "Pick", "selected": "1", "style": "menu"])
        XCTAssertEqual(menu.children.map { $0.props["label"] }, ["A", "B", "C"])
        XCTAssertEqual(Set(menu.children.map(\.id)).count, 3)
        androidButtonActions[menu.children[2].id]?()
        XCTAssertEqual(picked, "c")
        XCTAssertEqual(node(.segmented).props["style"], "segmented")
        XCTAssertEqual(node(.palette).props["selected"], "2")
    }

    func testDisabledPicker() {
        XCTAssertEqual(androidRenderView(Picker("p", options: ["a"]).disabled(true)).props["enabled"], "false")
    }

    /// Two pickers side by side pick for themselves.
    func testTwoPickers() {
        var picks: [String] = []
        let node = androidRenderView(HStack {
            Picker("p", options: ["a", "b"]) { picks.append("p\($0)") }
            Picker("q", options: ["a", "b"]) { picks.append("q\($0)") }
        })
        for picker in node.children { androidButtonActions[picker.children[1].id]?() }
        XCTAssertEqual(picks, ["p1", "q1"])
    }
}
