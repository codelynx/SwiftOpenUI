import XCTest
@testable import SwiftOpenUI

// #311: a container whose block is one statement holds that view as its
// content. A real container there (a stack, a Form, a GridRow) is one child,
// laid out by itself; only list content (a TupleView, ViewList, ForEach,
// Group, a conditional, a modifier over one) splices its elements.

final class SingleContainerChildTests: XCTestCase {
    private func typeName(_ view: any View) -> String {
        String(describing: type(of: view))
    }

    func testStackWithOneStackIsOneChild() {
        let v = VStack(spacing: 0) { HStack { Text("a1"); Text("b1") } }
        XCTAssertEqual(v.children.count, 1)
        XCTAssertTrue(typeName(v.children[0]).hasPrefix("HStack"), typeName(v.children[0]))

        let h = HStack { VStack { Text("a"); Text("b") } }
        XCTAssertEqual(h.children.count, 1)
        XCTAssertTrue(typeName(h.children[0]).hasPrefix("VStack"))

        let z = ZStack { VStack { Text("a"); Text("b") } }
        XCTAssertEqual(z.children.count, 1)
    }

    func testGroupAndFormWithOneStackAreOneChild() {
        let g = Group { VStack { Text("a"); Text("b") } }
        XCTAssertEqual(g.children.count, 1)
        XCTAssertEqual(identifiedChildren(of: g).count, 1)
        XCTAssertEqual(identifiedChildren(of: g)[0].path, ViewPath([.child(0)]))

        let f = Form { VStack { Text("a"); Text("b") } }
        XCTAssertEqual(f.children.count, 1)
    }

    func testGridRowWithOneStackIsOneCell() {
        let row = GridRow { HStack { Text("a"); Text("b") } }
        XCTAssertEqual(row.children.count, 1)
    }

    /// List content still splices: its elements are the container's.
    func testListContentStillSplices() {
        XCTAssertEqual(VStack { Group { Text("a"); Text("b") } }.children.count, 2)
        XCTAssertEqual(VStack { ForEach(0..<3, id: \.self) { Text("\($0)") } }.children.count, 3)
        XCTAssertEqual(HStack { Text("a"); Text("b") }.children.count, 2)
        // A modifier over a list applies to each element (#5).
        XCTAssertEqual(VStack { Group { Text("a"); Text("b") }.padding() }.children.count, 2)
        // A GridRow outside a Grid acts like a Group (#261).
        XCTAssertEqual(VStack { GridRow { Text("a"); Text("b") } }.children.count, 2)
    }

    /// A conditional contributes its branch; a stack in the branch stays
    /// one child.
    func testStackInAConditionalIsOneChild() {
        let flag = true
        let v = VStack {
            if flag { HStack { Text("a"); Text("b") } }
        }
        XCTAssertEqual(v.children.count, 1)
        XCTAssertTrue(typeName(v.children[0]).hasPrefix("HStack"), typeName(v.children[0]))
    }

    /// Two statements were already fine; they stay so.
    func testSeveralStatementsKeepTheStack() {
        let v = VStack { HStack { Text("a"); Text("b") }; Text("c") }
        XCTAssertEqual(v.children.count, 2)
    }
}
