import XCTest
@testable import SwiftOpenUI

// #261: outside a Grid, a GridRow acts like a Group, as in SwiftUI. Stacks
// see through it at render time (`stackElements`); Grids keep their rows.
// See docs/proposals/gridrow-outside-grid.md.

final class GridRowOutsideGridTests: XCTestCase {
    func testStackElementsOfGridRowAreItsCells() throws {
        let row = GridRow { Text("a"); Text("b") }
        XCTAssertTrue(isGridRow(row))
        let cells = try XCTUnwrap(stackElements(of: row))
        XCTAssertEqual(cells.map { ($0.view as? Text)?.content }, ["a", "b"])
        XCTAssertEqual(cells.map(\.path), [ViewPath([.child(0)]), ViewPath([.child(1)])])
    }

    func testStackElementsOfListContentIsListElements() throws {
        let group = Group { Text("a"); Text("b") }
        XCTAssertEqual(try XCTUnwrap(stackElements(of: group)).count, 2)
        XCTAssertNil(stackElements(of: Text("a")))
        XCTAssertFalse(isGridRow(Text("a")))
        XCTAssertFalse(isGridRow(group))
    }

    /// A Grid's rows stay rows: the builder doesn't splice a GridRow.
    func testGridKeepsItsRows() {
        let grid = Grid {
            GridRow { Text("a"); Text("b") }
            GridRow { Text("c"); Text("d") }
        }
        let rows = (grid.content as? MultiChildView)?.children ?? []
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy(isGridRow))
    }
}
