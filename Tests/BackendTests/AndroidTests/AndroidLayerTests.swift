import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// Overlay, shadow, GeometryReader, onChange and what fields inherit.
final class AndroidLayerTests: XCTestCase {
    private func find(_ type: String, in node: RenderNode) -> RenderNode? {
        node.type == type ? node : node.children.lazy.compactMap { self.find(type, in: $0) }.first
    }

    /// A host that renders `view` anew each time; `tree` is its newest.
    private func host<V: View>(_ view: @escaping () -> V) -> (host: AndroidViewHost, tree: () -> RenderNode) {
        var root = RenderNode(type: "empty")
        let host = AndroidViewHost {
            root = androidRenderView(view())
            return renderNodeToJSON(root)
        }
        _ = host.render()
        return (host, { root })
    }

    func testOverlayAndShadow() {
        let node = androidRenderView(Text("a").shadow(color: Color(red: 1, green: 0, blue: 0), radius: 2, y: 1)
            .overlay(Rectangle(), alignment: .topLeading))
        XCTAssertEqual(node.type, "overlay")
        XCTAssertEqual(node.props["alignment"], "topLeading")
        XCTAssertEqual(node.children.map(\.type), ["shadow", "filledShape"])
        XCTAssertEqual(node.children[0].props["radius"], "2.0")
        XCTAssertEqual(node.children[0].children.map(\.type), ["text"])
    }

    /// An overlay's text isn't at the edge of the view it's on.
    func testSpacingIgnoresTheOverlay() {
        let shape = androidRenderView(Rectangle().overlay(Text("a")))
        XCTAssertEqual(androidVerticalSpacingEdge(shape, top: true), .other)
        let text = androidRenderView(Text("a").overlay(Rectangle()))
        XCTAssertEqual(androidVerticalSpacingEdge(text, top: true), .text)
    }

    private struct Counter: View {
        @State var count = 0
        var body: some View { Button("\(count)") { count += 1 } }
    }

    /// The same kind of view under and over: each its own state.
    func testLayersKeepTheirState() throws {
        for background in [false, true] {
            let (host, tree) = host {
                Group {
                    if background { Counter().background { Counter() } } else { Counter().overlay(Counter()) }
                }
            }
            func labels(_ node: RenderNode) -> [String] {
                (node.type == "button" ? [node.props["label"] ?? ""] : []) + node.children.flatMap(labels)
            }
            func last(_ node: RenderNode) -> RenderNode? {
                node.children.reversed().lazy.compactMap { last($0) }.first ?? (node.type == "button" ? node : nil)
            }
            androidButtonActions[try XCTUnwrap(last(tree())).id]?()
            _ = host.render()
            _ = host.render()
            XCTAssertEqual(labels(tree()), ["0", "1"])
        }
    }

    func testLinearGradient() throws {
        let node = androidRenderView(LinearGradient(colors: [.red, .blue], startPoint: .leading, endPoint: .trailing))
        XCTAssertEqual(node.type, "canvas")
        let numbers = try XCTUnwrap(androidCanvasDrawings[node.id])(40, 10)
        XCTAssertEqual(Array(numbers.prefix(7)), [1, 1, 0, 5, 40, 5, 2], "filled, from the left's to the right's middle")
    }

    /// No content before the first size, and an onChange of it not at first.
    func testGeometryReader() throws {
        var changes: [String] = []
        let (host, tree) = host {
            GeometryReader { proxy in
                Text("\(Int(proxy.size.width))").onChange(of: proxy.size.width) { changes.append("\($0)>\($1)") }
            }
        }
        func measure(_ width: Double) throws -> Bool {
            try XCTUnwrap(androidGeometrySetters[tree().id])(GeometrySize(width: width, height: 20))
        }
        XCTAssertEqual(tree().type, "geometry")
        XCTAssertTrue(tree().children.isEmpty)
        XCTAssertTrue(try measure(100))
        _ = host.render()
        XCTAssertEqual(find("text", in: tree())?.props["content"], "100")
        XCTAssertFalse(try measure(100))
        XCTAssertTrue(try measure(50))
        _ = host.render()
        XCTAssertEqual(find("text", in: tree())?.props["content"], "50")
        XCTAssertEqual(changes, ["100.0>50.0"])
    }

    func testOnChange() {
        var value = 1, log: [String] = []
        let (host, _) = host {
            Text("a").onChange(of: value) { log.append("\($0)>\($1)") }.onChange(of: value, perform: { log.append("\($0)") })
        }
        _ = host.render()
        XCTAssertEqual(log, [])
        value = 2
        _ = host.render()
        XCTAssertEqual(log.sorted(), ["1>2", "2"])
    }

    func testFields() throws {
        var submitted = 0
        let view = VStack {
            TextField("t", text: .constant("x"))
            SecureField("s", text: .constant(""))
        }
        .textFieldStyle(.plain).onSubmit { submitted += 1 }.multilineTextAlignment(.center)
        let node = androidRenderView(view)
        XCTAssertEqual(node.props["align"], "center")
        for type in ["textfield", "securefield"] {
            let field = try XCTUnwrap(find(type, in: node))
            XCTAssertEqual(field.props["style"], "plain")
            XCTAssertEqual(field.props["submits"], "true")
            androidButtonActions[field.id]?()
        }
        XCTAssertEqual(submitted, 2)
        XCTAssertNil(androidRenderView(TextField("t", text: .constant(""))).props["submits"])
    }

    func testLabelsHidden() {
        XCTAssertEqual(androidRenderView(Toggle("t", isOn: .constant(true)).labelsHidden()).props["label"], "")
        XCTAssertEqual(androidRenderView(Toggle("t", isOn: .constant(true))).props["label"], "t")
    }

    func testStackAlignment() {
        XCTAssertEqual(androidRenderView(ZStack(alignment: .leading) { Text("a") }).props["alignment"], "leading")
    }
}

final class AndroidJSONTests: XCTestCase {
    /// Read back by Foundation's parser, whatever is in a text.
    func testJSON() throws {
        let text = "a \"b\" \\ \n\t\r\u{1} é 色 🎨"
        let child = RenderNode(type: "text")
        child.props = ["content": text, "b": ""]
        let root = RenderNode(type: "window")
        root.id = 9_007_199_254_740_993
        root.layout = ["x": 1.5, "width": 20]
        root.children = [child, RenderNode(type: "empty")]

        let json = renderNodeToJSON(root)
        XCTAssertTrue(json.hasPrefix(#"{"children":[{"props":{"b":"","content":"#), json)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["type"] as? String, "window")
        XCTAssertEqual(parsed["id"] as? String, "9007199254740993")
        XCTAssertEqual(parsed["layout"] as? [String: Double], ["x": 1.5, "width": 20])
        let children = try XCTUnwrap(parsed["children"] as? [[String: Any]])
        XCTAssertEqual(children.count, 2)
        XCTAssertEqual(children[0]["props"] as? [String: String], ["content": text, "b": ""])
        XCTAssertEqual(children[1] as? [String: String], ["type": "empty"])
    }
}
