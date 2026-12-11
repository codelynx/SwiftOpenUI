import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// A stack whose only child is another stack keeps that stack as one child
/// on Web (#311): `VStack { HStack { a; b } }` lays out one HStack, not `a`
/// above `b`. List content (a builder block, `ForEach`, `Group`) still
/// splices into the stack.
final class WebSingleStackChildTests: XCTestCase {

    func testVStackKeepsItsOnlyHStackAsOneChild() {
        let node = webDescribeView(VStack { HStack { Text("a"); Text("b") } })
        XCTAssertEqual(node.children.map(\.kind), [.hStack])
        XCTAssertEqual(node.children.first?.children.count, 2)
    }

    func testHStackKeepsItsOnlyVStackAsOneChild() {
        let node = webDescribeView(HStack { VStack { Text("a"); Text("b") } })
        XCTAssertEqual(node.children.map(\.kind), [.vStack])
    }

    func testZStackKeepsItsOnlyStackAsOneChild() {
        let node = webDescribeView(ZStack { VStack { Text("a"); Text("b") } })
        XCTAssertEqual(node.children.map(\.kind), [.vStack])
    }

    func testListContentStillSplices() {
        let block = webDescribeView(VStack { Text("a"); Text("b") })
        XCTAssertEqual(block.children.count, 2)
        let forEach = webDescribeView(VStack { ForEach(0..<3, id: \.self) { Text("\($0)") } })
        XCTAssertEqual(forEach.children.count, 3)
        let group = webDescribeView(VStack { Group { Text("a"); Text("b") } })
        XCTAssertEqual(group.children.count, 2)
    }

    func testModifiedListContentStillDistributes() {
        let node = webDescribeView(VStack { ForEach(0..<2, id: \.self) { Text("\($0)") }.padding(4) })
        XCTAssertEqual(node.children.count, 2)
    }
}
