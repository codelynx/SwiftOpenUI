import XCTest
@testable import SwiftOpenUI

/// SwiftUI's lazy stack initializers (#296): `@ViewBuilder` content, each
/// `ForEach` element a row, built only when asked for.
final class LazyStackInitTests: XCTestCase {
    private struct Item: Identifiable {
        let id: Int
    }

    private final class Counter {
        var built = 0
    }

    func testForEachContentIsOneRowPerElementKeyedByElementID() {
        let items = [Item(id: 10), Item(id: 20), Item(id: 30)]
        let stack = LazyVStack { ForEach(items) { Text("item \($0.id)") } }
        XCTAssertEqual(stack.items.map(\.id), [AnyHashable(10), AnyHashable(20), AnyHashable(30)])
    }

    /// A ForEach that is the whole content builds no row view until the
    /// backend asks for the row.
    func testForEachRowsAreBuiltOnlyWhenAsked() {
        let counter = Counter()
        let stack = LazyVStack {
            ForEach(0..<1000, id: \.self) { i in
                let _ = { counter.built += 1 }()
                Text("row \(i)")
            }
        }
        XCTAssertEqual(stack.items.count, 1000)
        XCTAssertEqual(counter.built, 0, "rows were built when the stack was created")
        _ = stack.contentBuilder(stack.items[500])
        XCTAssertEqual(counter.built, 1)
    }

    func testMixedContentGivesEachViewItsOwnRow() {
        let stack = LazyVStack {
            Text("header")
            ForEach([Item(id: 1), Item(id: 2)]) { Text("item \($0.id)") }
            Text("footer")
        }
        XCTAssertEqual(stack.items.count, 4)
        XCTAssertEqual(Set(stack.items.map(\.id)).count, 4, "two rows share an id")
    }

    func testConditionalContent() {
        let shown = LazyVStack { if true { Text("a") } }
        XCTAssertEqual(shown.items.count, 1)
        let hidden = LazyVStack { if false { Text("a") } }
        XCTAssertEqual(hidden.items.count, 0)
    }

    func testSingleViewContentIsOneRow() {
        let stack = LazyVStack { Text("only") }
        XCTAssertEqual(stack.items.count, 1)
    }

    func testAlignmentSpacingAndPinnedViewsAreKept() {
        let stack = LazyVStack(alignment: .leading, spacing: 12, pinnedViews: [.sectionHeaders]) {
            ForEach(0..<3, id: \.self) { Text("\($0)") }
        }
        XCTAssertEqual(stack.alignment, .leading)
        XCTAssertEqual(stack.spacing, 12)
        XCTAssertEqual(stack.pinnedViews, [.sectionHeaders])

        let hstack = LazyHStack(alignment: .top, spacing: 4) { ForEach(0..<3, id: \.self) { Text("\($0)") } }
        XCTAssertEqual(hstack.alignment, .top)
        XCTAssertEqual(hstack.spacing, 4)
        XCTAssertEqual(hstack.items.count, 3)
    }

    /// As in SwiftUI, the default is the platform's stack spacing; the data
    /// initializer keeps its spacing of 0.
    func testDefaultSpacing() {
        let swiftUIForm = LazyVStack { ForEach(0..<3, id: \.self) { Text("\($0)") } }
        XCTAssertEqual(swiftUIForm.spacing, stackDefaultSpacing)
        XCTAssertEqual(swiftUIForm.alignment, .center)
        let dataForm = LazyVStack([1, 2, 3]) { Text("\($0)") }
        XCTAssertEqual(dataForm.spacing, 0)
    }
}
