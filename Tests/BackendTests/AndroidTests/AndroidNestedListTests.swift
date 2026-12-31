import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// A container lays out every view of the lists in it, however they're
/// nested or styled. A "group" node among its children would be a padded
/// column of its own in Compose.
final class AndroidNestedListTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    /// A node as text: its type, or a text's content, around its children.
    private func describe(_ node: RenderNode) -> String {
        if node.type == "text" { return node.props["content"] ?? "" }
        let span = node.props["gridColumns"].map { ":\($0)" } ?? ""
        return node.type + span + "(" + node.children.map(describe).joined(separator: " ") + ")"
    }

    private func nodes<V: View>(_ view: V) -> String { describe(androidRenderView(view)) }

    private let pairs = ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") }

    func testListsInsideListsJoinTheContainer() {
        XCTAssertEqual(nodes(HStack { pairs }), "hstack(a1 b1 a2 b2)")
        XCTAssertEqual(nodes(VStack { pairs; Text("c") }), "vstack(a1 b1 a2 b2 c)")
        XCTAssertEqual(nodes(ZStack { pairs }), "zstack(a1 b1 a2 b2)")
        XCTAssertEqual(nodes(List { pairs }), "list(a1 b1 a2 b2)")
        XCTAssertEqual(nodes(Form { pairs }), "group(a1 b1 a2 b2)")
        XCTAssertEqual(nodes(HStack { ForEach([1, 2, 3], id: \.self) { i in if i != 2 { Text("a\(i)") } } }), "hstack(a1 a3)")
        XCTAssertEqual(nodes(HStack { ForEach([1, 2], id: \.self) { i in ForEach([3, 4], id: \.self) { Text("\(i)\($0)") } } }),
                       "hstack(13 14 23 24)")
    }

    /// On its own, a list is one group.
    func testListOnItsOwn() {
        XCTAssertEqual(nodes(pairs), "group(a1 b1 a2 b2)")
        XCTAssertEqual(nodes(Group { pairs }), "group(a1 b1 a2 b2)")
        XCTAssertEqual(nodes(ScrollView { Text("x"); pairs }), "scrollview(group(x a1 b1 a2 b2))")
    }

    func testStylesApplyToEachView() {
        XCTAssertEqual(nodes(HStack { Group { Text("a"); Text("b") }.foregroundColor(.red); Text("c") }),
                       "hstack(foregroundColor(a) foregroundColor(b) c)")
        XCTAssertEqual(nodes(HStack { GridRow { Text("a"); Text("b") }.padding(4) }), "hstack(padding(a) padding(b))")
        XCTAssertEqual(nodes(HStack { HStack { Text("a"); Text("b") }.foregroundColor(.red) }),
                       "hstack(foregroundColor(hstack(a b)))")
    }

    func testModifiedGridRowsStayRows() {
        XCTAssertEqual(nodes(Grid { GridRow { Text("a"); Text("b") }.padding(4) }), "grid(gridrow(padding(a) padding(b)))")
        XCTAssertEqual(nodes(Grid { ForEach([1, 2], id: \.self) { i in GridRow { Text("a\(i)"); Text("b\(i)") } }.foregroundColor(.red) }),
                       "grid(gridrow(foregroundColor(a1) foregroundColor(b1)) gridrow(foregroundColor(a2) foregroundColor(b2)))")
        XCTAssertEqual(nodes(Grid { GridRow { Text("a").gridCellColumns(2); Text("b") }.padding(4); Text("c").padding(4) }),
                       "grid(gridrow(padding:2(a) padding(b)) padding(c))")
    }

    /// Every node has its own id, the same in each render.
    func testNodeIDsAreDistinctAndStable() {
        func ids() -> [Int64] {
            androidBeginRenderPass()
            func all(_ node: RenderNode) -> [Int64] { [node.id] + node.children.flatMap(all) }
            return all(androidRenderView(VStack {
                HStack { pairs }
                Grid { ForEach([1, 2], id: \.self) { _ in GridRow { Text("a"); Text("b") }.padding(4) } }
            }))
        }
        let first = ids()
        XCTAssertEqual(Set(first).count, first.count)
        XCTAssertFalse(first.contains(0))
        XCTAssertEqual(ids(), first)
    }
}
