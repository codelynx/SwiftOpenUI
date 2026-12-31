import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// A custom view's views join its container, and it keeps its state without
/// a node of its own (docs/proposals/multi-view-bodies.md).
final class AndroidMultiViewBodyTests: XCTestCase {
    private var host: AndroidViewHost!
    private var root: RenderNode!

    override func setUp() {
        super.setUp()
        bindings = [:]
        log = []
    }

    private func show<V: View>(_ view: V) {
        host = AndroidViewHost { [unowned self] in
            root = androidRenderView(view)
            return ""
        }
        _ = host.render()
    }

    private func set(_ name: String, _ value: Int, line: UInt = #line) {
        guard let binding = bindings[name] else { return XCTFail("no \(name)", line: line) }
        binding.wrappedValue = value
        XCTAssertTrue(host.needsRebuild, line: line)
        host.needsRebuild = false
        host.rebuild()
    }

    /// `type(child child …)`; a text is its string.
    private func describe(_ node: RenderNode) -> String {
        node.type == "text" ? node.props["content"]! : "\(node.type)(\(node.children.map(describe).joined(separator: " ")))"
    }

    private func shown<V: View>(_ view: V) -> String {
        show(view)
        return describe(root)
    }

    func testContainers() {
        XCTAssertEqual(shown(HStack { Two(); Text("c") }), "hstack(a b c)")
        XCTAssertEqual(shown(VStack { StatefulTwo(); Text("c") }), "vstack(a b c)")
        XCTAssertEqual(shown(ZStack { StatefulTwo() }), "zstack(a b)")
        XCTAssertEqual(shown(List { StatefulTwo(); Text("c") }), "list(a b c)")
        XCTAssertEqual(shown(HStack { Text("a"); Empty(); Text("c") }), "hstack(a c)")
        XCTAssertEqual(shown(Grid { GridRow { StatefulTwo(); Text("c") }; OneRow() }), "grid(gridrow(a b c) gridrow(d e))")
        XCTAssertEqual(shown(Grid(columns: 2) { Two(); Text("c") }), "grid(gridrow(a b) gridrow(c))")
    }

    func testModifiers() {
        XCTAssertEqual(shown(HStack { StatefulTwo().padding(10); Text("c") }), "hstack(padding(a) padding(b) c)")
        XCTAssertEqual(shown(HStack { Two().modifier(AddsOne()); Text("c") }), "hstack(a b extra c)")
        XCTAssertEqual(shown(Two().padding(10)), "group(padding(a) padding(b))")
        XCTAssertEqual(shown(Two().modifier(Stacks())), "vstack(a b)")
        XCTAssertEqual(shown(Text("a").modifier(Stacks())), "vstack(a)")
        XCTAssertEqual(shown(Two()), "group(a b)")
    }

    /// 2, 3, 0, then 1 view, as in SwiftUI: the view and its siblings keep
    /// their state, a view in it that goes loses its own.
    func testTheNumberOfViewsChanges() {
        XCTAssertEqual(shown(HStack { Counted(); Item(name: "sib") }), "hstack(k0:0 k1:0 sib:0)")
        set("sib", 7)
        set("k0", 3)
        XCTAssertEqual(describe(root), "hstack(k0:3 k1:0 sib:7)")
        log = []
        set("count", 3)
        XCTAssertEqual(describe(root), "hstack(k0:3 k1:0 k2:0 sib:7)")
        XCTAssertEqual(log, ["body 3", "k2 appears"])
        log = []
        set("count", 0)
        XCTAssertEqual(describe(root), "hstack(sib:7)")
        XCTAssertEqual(log.first, "body 0")
        XCTAssertEqual(Set(log.dropFirst()), ["k0 disappears", "k1 disappears", "k2 disappears"])
        set("count", 1)
        XCTAssertEqual(describe(root), "hstack(k0:0 sib:7)")
    }

    func testViewsOfOneTypeDoNotShareState() {
        XCTAssertEqual(shown(HStack { Pair(name: "x"); Pair(name: "y"); ForEach([1, 2], id: \.self) { Pair(name: "e\($0)") } }),
                       "hstack(x:0 | y:0 | e1:0 | e2:0 |)")
        set("y", 5)
        set("e2", 6)
        XCTAssertEqual(describe(root), "hstack(x:0 | y:5 | e1:0 | e2:6 |)")
    }

    /// A modifier's body runs once, and the view in it keeps its state.
    func testStateInACustomModifier() {
        XCTAssertEqual(shown(HStack { Pair(name: "x").modifier(AddsOne()); Text("c") }), "hstack(x:0 | extra c)")
        set("x", 5)
        XCTAssertEqual(describe(root), "hstack(x:5 | extra c)")
    }
}

nonisolated(unsafe) private var bindings: [String: Binding<Int>] = [:]
nonisolated(unsafe) private var log: [String] = []

private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct StatefulTwo: View { @SwiftOpenUI.State private var n = 0; @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct Empty: View { var body: some View { EmptyView() } }
private struct OneRow: View { var body: some View { GridRow { Text("d"); Text("e") } } }
private struct AddsOne: ViewModifier { @ViewBuilder func body(content: Content) -> some View { content; Text("extra") } }
private struct Stacks: ViewModifier { func body(content: Content) -> some View { VStack { content } } }

private struct Counted: View {
    @SwiftOpenUI.State private var count = 2
    var body: some View {
        bindings["count"] = $count
        log.append("body \(count)")
        return ForEach(Array(0..<count), id: \.self) { i in
            Item(name: "k\(i)").onAppear { log.append("k\(i) appears") }.onDisappear { log.append("k\(i) disappears") }
        }
    }
}

private struct Item: View {
    let name: String
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        bindings[name] = $n
        return Text("\(name):\(n)")
    }
}

private struct Pair: View {
    let name: String
    @SwiftOpenUI.State private var n = 0
    @ViewBuilder var body: some View {
        let _ = { bindings[name] = $n }()
        Text("\(name):\(n)")
        Text("|")
    }
}
