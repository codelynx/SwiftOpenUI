import XCTest
@testable import SwiftOpenUI

/// SwiftUI's lazy grid initializers and `GridItem` sizes (#296).
final class LazyGridInitTests: XCTestCase {
    private struct Item: Identifiable {
        let id: Int
    }

    private final class Counter {
        var built = 0
    }

    /// SwiftUI's spellings compile and keep their values.
    func testGridItemSizesAsInSwiftUI() {
        let flexible = GridItem(.flexible())
        guard case .flexible(let min, let max) = flexible.size else { return XCTFail("not flexible") }
        XCTAssertEqual(min, 10)
        XCTAssertEqual(max, .infinity)

        let bounded = GridItem(.flexible(minimum: 50, maximum: 200), spacing: 4, alignment: .leading)
        guard case .flexible(let lo, let hi) = bounded.size else { return XCTFail("not flexible") }
        XCTAssertEqual(lo, 50)
        XCTAssertEqual(hi, 200)
        XCTAssertEqual(bounded.spacing, 4)
        XCTAssertEqual(bounded.alignment, .leading)

        guard case .fixed(let width) = GridItem(.fixed(80)).size else { return XCTFail("not fixed") }
        XCTAssertEqual(width, 80)

        guard case .adaptive(let amin, let amax) = GridItem(.adaptive(minimum: 60, maximum: 120)).size else {
            return XCTFail("not adaptive")
        }
        XCTAssertEqual(amin, 60)
        XCTAssertEqual(amax, 120)

        XCTAssertNil(GridItem().spacing)
        XCTAssertNil(GridItem().alignment)
    }

    func testLazyVGridForEachIsOneCellPerElementBuiltWhenAsked() {
        let counter = Counter()
        let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
        let grid = LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach((0..<300).map(Item.init)) { item in
                let _ = { counter.built += 1 }()
                Text("cell \(item.id)")
            }
        }
        XCTAssertEqual(grid.gridItems.count, 3)
        XCTAssertEqual(grid.items.count, 300)
        XCTAssertEqual(grid.items[7].id, AnyHashable(7))
        XCTAssertEqual(counter.built, 0, "cells were built when the grid was created")
        _ = grid.contentBuilder(grid.items[7])
        XCTAssertEqual(counter.built, 1)
        XCTAssertEqual(grid.alignment, .leading)
        XCTAssertEqual(grid.spacing, 12)
    }

    func testLazyHGrid() {
        let grid = LazyHGrid(rows: [GridItem(.fixed(40)), GridItem(.fixed(40))], alignment: .top,
                             pinnedViews: [.sectionHeaders]) {
            ForEach(0..<10, id: \.self) { Text("\($0)") }
        }
        XCTAssertEqual(grid.gridItems.count, 2)
        XCTAssertEqual(grid.items.count, 10)
        XCTAssertEqual(grid.alignment, .top)
        XCTAssertEqual(grid.spacing, stackDefaultSpacing)
        XCTAssertEqual(grid.pinnedViews, [.sectionHeaders])
    }

    /// The layout configuration GTK4 uses still goes by item count and the
    /// adaptive minimum.
    func testLazyGridConfigurationWithSwiftUISizes() {
        XCTAssertEqual(
            computeLazyGridConfiguration(gridItems: [GridItem(.fixed(80)), GridItem(.flexible())]),
            LazyGridConfiguration(minColumns: 2, maxColumns: 2, adaptiveMinimum: 0))
        XCTAssertEqual(
            computeLazyGridConfiguration(gridItems: [GridItem(.adaptive(minimum: 90, maximum: 150))]),
            LazyGridConfiguration(minColumns: 1, maxColumns: 100, adaptiveMinimum: 90))
    }

    /// The count initializers make flexible items.
    func testCountInitializersMakeFlexibleItems() {
        let grid = LazyVGrid(columns: 4, data: [1, 2, 3]) { Text("\($0)") }
        XCTAssertEqual(grid.gridItems.count, 4)
        guard case .flexible = grid.gridItems[0].size else { return XCTFail("not flexible") }
    }
}
