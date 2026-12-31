import XCTest
@testable import SwiftOpenUI

/// #194: a GridRow's cells.
final class GridRowTests: XCTestCase {

    func testSingleCellIsOneCell() {
        let row = GridRow { Text("only") }
        XCTAssertEqual(row.children.count, 1)
        XCTAssertTrue(row.children.first is Text)
    }

    /// A single modified view is one cell, modifiers included.
    func testSingleModifiedCellKeepsItsModifiers() {
        let row = GridRow { Text("a").padding() }
        XCTAssertEqual(row.children.count, 1)
        XCTAssertFalse(row.children.first is Text, "the padding was dropped")
    }

    func testSeveralCells() {
        let row = GridRow {
            Text("a")
            Text("b")
            Text("c")
        }
        XCTAssertEqual(row.children.count, 3)
    }

    /// A single stateful view is one cell too.
    func testSingleCustomViewIsOneCell() {
        struct Cell: View {
            let label: String
            var body: some View { Text(label) }
        }
        let row = GridRow { Cell(label: "x") }
        XCTAssertEqual(row.children.count, 1)
        XCTAssertTrue(row.children.first is Cell)
    }

    /// A row's cells are identified as a stack's children are: by their
    /// `ForEach` element, and by statement, so an `if` doesn't shift them.
    func testCellsHaveTheirElementsPaths() {
        func paths(_ ids: [Int], banner: Bool) -> [ViewPath] {
            identifiedChildren(of: GridRow {
                if banner { Text("new") }
                Text("a")
                ForEach(ids, id: \.self) { Text("\($0)") }
            }).map(\.path)
        }
        let before = paths([1, 2], banner: false), after = paths([0, 1, 2], banner: true)
        XCTAssertEqual([before.count, after.count], [3, 5])
        XCTAssertEqual([after[1], after[3], after[4]], before)
        XCTAssertEqual(identifiedChildren(of: GridRow { Text("only") }).map(\.path), [ViewPath([.child(0)])])
    }
}
