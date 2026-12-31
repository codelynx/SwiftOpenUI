import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// A view without a renderer doesn't end the app (#534).
final class AndroidFallbackTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    private func describe(_ node: RenderNode) -> String {
        if node.type == "text" { return node.props["content"] ?? "" }
        return node.type + "(" + node.children.map(describe).joined(separator: " ") + ")"
    }
    private func nodes<V: View>(_ view: V) -> String { describe(androidRenderView(view)) }

    func testAModifierShowsItsContent() {
        let text = Text("a")
        XCTAssertEqual(nodes(text.bold()), "a")
        XCTAssertEqual(nodes(text.italic().fontWeight(.light).underline().strikethrough()), "a")
        XCTAssertEqual(nodes(text.cornerRadius(4).shadow(radius: 2).blur(radius: 1).rotationEffect(.degrees(4))), "a")
        XCTAssertEqual(nodes(text.overlay(Text("over"))), "a")
        XCTAssertEqual(nodes(text.lineLimit(1).lineSpacing(2).multilineTextAlignment(.center)), "a")
        XCTAssertEqual(nodes(text.disabled(true).hidden().clipped().help("h").position(x: 1, y: 2)), "a")
        XCTAssertEqual(nodes(text.onChange(of: 1) { _ in }.onSubmit { }.tag(1).keyboardShortcut(.defaultAction)), "a")
        XCTAssertEqual(nodes(text.popover(isPresented: .constant(true)) { Text("p") }), "a")
        XCTAssertEqual(nodes(text.fullScreenCover(isPresented: .constant(true)) { Text("c") }), "a")
        XCTAssertEqual(nodes(text.confirmationDialog("t", isPresented: .constant(true), actions: [])), "a")
        XCTAssertEqual(nodes(text.contextMenu { MenuItem("b") { } }), "a")
        XCTAssertEqual(nodes(text.searchable(text: .constant(""))), "a")
    }

    func testOverAListAndInAContainer() {
        XCTAssertEqual(nodes(HStack { ForEach([1, 2], id: \.self) { Text("a\($0)") }.cornerRadius(4); Text("c") }), "hstack(a1 a2 c)")
        XCTAssertEqual(nodes(VStack { Text("a").bold(); Text("b") }.disabled(true)), "vstack(a b)")
    }

    func testAViewIsNamed() {
        XCTAssertEqual(nodes(VStack { Label("l", systemImage: "star"); Text("b") }), "vstack([Label] b)")
        XCTAssertEqual(nodes(Image(systemName: "star")), "[Image]")
        XCTAssertEqual(nodes(LinearGradient(colors: [.red], startPoint: .top, endPoint: .bottom)), "[LinearGradient]")
        XCTAssertEqual(nodes(GeometryReader { _ in Text("a") }), "[GeometryReader]")
    }

    private struct Pair: View { let n: Int; var body: some View { Text("p\(n)"); Text("q\(n)") } }

    func testLazyStacks() {
        XCTAssertEqual(nodes(LazyVStack { ForEach([1, 2], id: \.self) { Text("a\($0)") }; Text("z") }), "vstack(a1 a2 z)")
        XCTAssertEqual(nodes(LazyHStack { ForEach([1, 2], id: \.self) { Pair(n: $0) } }), "hstack(p1 q1 p2 q2)")
        XCTAssertEqual(nodes(LazyVStack([1, 2]) { Text("a\($0)") }), "vstack(a1 a2)")
        XCTAssertEqual(nodes(ScrollView { LazyVStack { Section { Text("a") } header: { Text("h") } } }), "scrollview(vstack(h a))")
    }

    func testLazyGrids() {
        let cells = ForEach(Array(1...5), id: \.self) { Text("\($0)") }
        let two = [GridItem(.flexible()), GridItem(.flexible())]
        XCTAssertEqual(nodes(LazyVGrid(columns: two) { cells }), "grid(gridrow(1 2) gridrow(3 4) gridrow(5))")
        XCTAssertEqual(nodes(LazyHGrid(rows: two) { cells }), "grid(gridrow(1 3 5) gridrow(2 4))")
        XCTAssertEqual(nodes(LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))]) { cells }), "grid(gridrow(1 2 3) gridrow(4 5))")
    }

    func testOtherContainers() {
        XCTAssertEqual(nodes(Section { Pair(n: 1) } header: { Text("h") } footer: { Text("f") }), "vstack(h p1 q1 f)")
        XCTAssertEqual(nodes(Section { Text("a") }), "vstack(a)")
        XCTAssertEqual(nodes(ScrollViewReader { _ in Text("a") }), "a")
        XCTAssertEqual(nodes(ViewThatFits { Text("a"); Text("b") }), "a")
    }

    /// Siblings keep ids of their own, which buttons' actions go by, and
    /// Compose places them.
    func testHorizontalGridCells() {
        let node = androidRenderView(LazyHGrid(rows: [GridItem(.flexible()), GridItem(.flexible())]) {
            ForEach(Array(1...4), id: \.self) { i in Button("b\(i)") { } }
        })
        let buttons = node.children.flatMap(\.children).map(\.id)
        XCTAssertEqual(buttons.count, 4)
        XCTAssertEqual(Set(buttons).count, 4)
        XCTAssertTrue(node.children.flatMap(\.children).allSatisfy { $0.layout == nil })
    }
}
