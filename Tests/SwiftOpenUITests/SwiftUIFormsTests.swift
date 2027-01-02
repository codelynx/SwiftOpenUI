import XCTest
import SwiftOpenUI

final class SwiftUIFormsTests: XCTestCase {
    func testForEachTakesAnyRandomAccessCollection() {
        let pairs: KeyValuePairs<Int, String> = [2: "b", 1: "a"]
        let keyed = ForEach(pairs, id: \.key) { Text($0.value) }
        XCTAssertEqual(keyed.children.compactMap { ($0 as? Text)?.content }, ["b", "a"])

        let sliced = ForEach([1, 2, 3].dropFirst(), id: \.self) { Text("\($0)") }
        XCTAssertEqual(sliced.children.count, 2)

        let array = ForEach([1, 2], id: \.self) { Text("\($0)") }
        XCTAssertEqual(array.data, [1, 2])
    }

    func testOnChangeTakesAClosureWithoutParameters() {
        var count = 0
        let view = Text("a").onChange(of: 1) { count += 1 }
        view.action(1, 2)
        XCTAssertEqual(count, 1)
    }

    func testBackgroundTakesAColorAndAShape() {
        let color = Text("a").background(.green.opacity(0.15), in: Capsule())
        XCTAssertEqual(color.background.color, Color.green.opacity(0.15))
        let hierarchical = Text("a").background(.quaternary, in: Capsule())
        XCTAssertEqual(hierarchical.background.color, Color.quaternary)
    }

    func testAccessibilityHiddenKeepsItsContent() {
        XCTAssertTrue(Text("a").accessibilityHidden(true).isHidden)
        XCTAssertEqual(Text("a").accessibilityHidden(false).content.content, "a")
    }

    func testFoundationIsReexported() {
        XCTAssertEqual(Date(timeIntervalSince1970: 0).timeIntervalSince1970, 0)
    }
}
