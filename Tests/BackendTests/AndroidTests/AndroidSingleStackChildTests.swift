import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// A stack whose only child is another stack keeps that stack as one child
/// on Android (#399, #311): `VStack { HStack { a; b } }` lays out one
/// HStack, not `a` above `b`. List content (a builder block, `ForEach`,
/// `Group`) still splices into the stack.
final class AndroidSingleStackChildTests: XCTestCase {

    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    func testVStackKeepsItsOnlyHStackAsOneChild() {
        let node = androidRenderView(VStack { HStack { Text("a"); Text("b") } })
        XCTAssertEqual(node.children.map(\.type), ["hstack"])
        XCTAssertEqual(node.children.first?.children.map(\.type), ["text", "text"])
    }

    func testHStackKeepsItsOnlyVStackAsOneChild() {
        let node = androidRenderView(HStack { VStack { Text("a"); Text("b") } })
        XCTAssertEqual(node.children.map(\.type), ["vstack"])
    }

    func testZStackKeepsItsOnlyStackAsOneChild() {
        let node = androidRenderView(ZStack { VStack { Text("a"); Text("b") } })
        XCTAssertEqual(node.children.map(\.type), ["vstack"])
    }

    func testHStackInAGroupInAVStackStaysOneChild() {
        let node = androidRenderView(VStack { Group { HStack { Text("a"); Text("b") } } })
        XCTAssertEqual(node.children.map(\.type), ["hstack"])
    }

    func testListContentStillSplices() {
        XCTAssertEqual(androidRenderView(VStack { Text("a"); Text("b") }).children.count, 2)
        XCTAssertEqual(androidRenderView(VStack { ForEach(0..<3, id: \.self) { Text("\($0)") } }).children.count, 3)
        XCTAssertEqual(androidRenderView(VStack { Group { Text("a"); Text("b") } }).children.count, 2)
    }

    func testModifiedListContentStillDistributes() {
        let node = androidRenderView(VStack { ForEach(0..<2, id: \.self) { Text("\($0)") }.padding(4) })
        XCTAssertEqual(node.children.count, 2)
    }

    /// A bare builder block rendered on its own is still a group of its
    /// children (not rendered as itself, which would recurse).
    func testBareListContentIsAGroup() {
        let node = androidRenderView(Group { Text("a"); Text("b") })
        XCTAssertEqual(node.children.map(\.type), ["text", "text"])
    }
}
