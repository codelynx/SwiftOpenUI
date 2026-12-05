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
}
