import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// A style modifier over list content (`Group { ... }.foregroundColor(.cyan)`)
/// applies to each element on Web, so the elements stay the stack's own
/// children instead of running together in one wrapper box.
final class WebStyledListTests: XCTestCase {

    func testForegroundColorOverGroupStylesEachElement() {
        let node = webDescribeView(VStack {
            Text("Group")
            Group { Text("1"); Text("2"); Text("3") }.foregroundColor(.cyan)
        })
        XCTAssertEqual(node.children.map(\.kind), [.text, .foregroundColor, .foregroundColor, .foregroundColor])
        XCTAssertEqual(node.children[1].children.map(\.kind), [.text])
    }

    func testForEachUnderNestedStylesStylesEachElement() {
        let stack = HStack { ForEach(0..<3, id: \.self) { Text("\($0)") }.bold().foregroundColor(.red) }
        let elements = webStackElements(of: stack.content) ?? []
        XCTAssertEqual(elements.count, 3)
        // Outer modifier outside, inner inside: foregroundColor(bold(Text)).
        let first = elements[0].view
        XCTAssertTrue(first is ForegroundColorView<BoldView<Text>>, "\(type(of: first))")
    }

    func testFontOverGroupStylesEachElement() {
        let node = webDescribeView(VStack { Group { Text("a"); Text("b") }.font(.caption) })
        XCTAssertEqual(node.children.count, 2)
    }

    func testStyleOverOneViewStaysOneChild() {
        let node = webDescribeView(VStack { Text("a").foregroundColor(.red); HStack { Text("b"); Text("c") }.bold() })
        XCTAssertEqual(node.children.count, 2)
    }

    func testElementPathsAreTheListElementsPaths() {
        let group = Group { Text("1"); Text("2") }
        let styled = webStackElements(of: group.foregroundColor(.cyan))?.map(\.path)
        XCTAssertEqual(styled, listElements(of: group)?.map(\.path))
    }
}
