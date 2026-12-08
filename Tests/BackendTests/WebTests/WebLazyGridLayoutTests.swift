import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

// #296 on Web: lazy grids apply GridItem sizes, spacing and alignment. The
// DOM isn't available on macOS, so these check the cells the renderer
// builds one element each for, their paths, and the generated CSS; the DOM
// is checked in Chrome.

final class WebLazyGridLayoutTests: XCTestCase {
    private func grid() -> LazyVGrid<LazyStackRow, AnyView> {
        LazyVGrid(columns: [GridItem(), GridItem()]) {
            ForEach(0..<5) { i in Text("cell \(i)") }
        }
    }

    // MARK: - Cells

    /// One cell, so one element, per ForEach element, each at its
    /// element's path: the same in every build of the parent, so a cell's
    /// @State is kept across the parent's rebuilds.
    func testSwiftUIFormHasOneCellPerElementAtStablePaths() {
        let first = grid(), rebuilt = grid()
        XCTAssertEqual(first.items.count, 5)
        XCTAssertEqual(webLazyItemPaths(first.items), webLazyItemPaths(rebuilt.items))
        XCTAssertEqual(Set(webLazyItemPaths(first.items)).count, 5, "cells share a path")
    }

    // MARK: - Track sizes

    func testTrackSizes() {
        XCTAssertEqual(webGridTrackSize(.fixed(60)), "60px")
        XCTAssertEqual(webGridTrackSize(.flexible()), "minmax(10px, 1fr)")
        XCTAssertEqual(webGridTrackSize(.flexible(minimum: 20, maximum: 80)), "minmax(20px, 80px)")
        XCTAssertEqual(webGridTrackSize(.adaptive(minimum: 50)), "repeat(auto-fill, minmax(50px, 1fr))")
        XCTAssertEqual(webGridTrackSize(.adaptive(minimum: 50, maximum: 90)), "repeat(auto-fill, minmax(50px, 90px))")
    }

    func testMixedItemsKeepTheirOrder() {
        let tracks = webLazyGridTracks([GridItem(.fixed(60)), GridItem(.flexible()), GridItem(.fixed(40))])
        XCTAssertEqual(tracks, WebLazyGridTracks(template: "60px minmax(10px, 1fr) 40px", gap: 8, lines: nil))
    }

    // MARK: - Spacing

    func testDefaultSpacingIsEight() {
        XCTAssertEqual(webLazyGridTracks([GridItem(), GridItem()]).gap, 8)
        XCTAssertTrue(style(grid()).contains("row-gap: 8px;"))
    }

    func testGridSpacingIsTheRowGap() {
        let spaced = LazyVGrid(columns: [GridItem()], spacing: 12) { ForEach(0..<2) { i in Text("\(i)") } }
        XCTAssertTrue(style(spaced).contains("row-gap: 12px;"))
    }

    func testEqualItemSpacingIsTheColumnGap() {
        let tracks = webLazyGridTracks([GridItem(spacing: 12), GridItem(spacing: 12), GridItem()])
        XCTAssertEqual(tracks.gap, 12)
        XCTAssertNil(tracks.lines)
    }

    /// Differing spacings are spacer tracks, and each item's cells go on
    /// the line its track starts at.
    func testDifferingItemSpacingIsSpacerTracks() {
        let tracks = webLazyGridTracks([GridItem(spacing: 2), GridItem(spacing: 24), GridItem()])
        XCTAssertEqual(tracks, WebLazyGridTracks(
            template: "minmax(10px, 1fr) 2px minmax(10px, 1fr) 24px minmax(10px, 1fr)",
            gap: 0, lines: [1, 3, 5]))
    }

    /// An adaptive item's spacing is also the space between its columns.
    func testAdaptiveSpacingIsTheGap() {
        let tracks = webLazyGridTracks([GridItem(.adaptive(minimum: 50), spacing: 4)])
        XCTAssertEqual(tracks, WebLazyGridTracks(template: "repeat(auto-fill, minmax(50px, 1fr))", gap: 4, lines: nil))
    }

    // MARK: - Alignment

    func testGridAlignmentPlacesCells() {
        for (alignment, justify) in [(HorizontalAlignment.leading, "start"), (.center, "center"), (.trailing, "end")] {
            let aligned = LazyVGrid(columns: [GridItem()], alignment: alignment) { ForEach(0..<2) { i in Text("\(i)") } }
            XCTAssertTrue(style(aligned).contains("justify-items: \(justify); align-items: center;"), "\(alignment)")
        }
    }

    /// A cell takes its own GridItem's alignment: its place along the
    /// items, or the one adaptive item; unknown with an adaptive item among
    /// others.
    func testCellsGridItem() {
        let items = [GridItem(alignment: .leading), GridItem(alignment: .trailing)]
        XCTAssertEqual((0..<4).map { webGridItemIndex(ofCell: $0, in: items) }, [0, 1, 0, 1])
        XCTAssertEqual(webGridItemIndex(ofCell: 3, in: [GridItem(.adaptive(minimum: 40))]), 0)
        XCTAssertNil(webGridItemIndex(ofCell: 0, in: [GridItem(.adaptive(minimum: 40)), GridItem()]))
    }

    // MARK: - LazyHGrid

    func testLazyHGrid() {
        let row = LazyHGrid(rows: [GridItem(.fixed(24)), GridItem(.fixed(24))], alignment: .top, spacing: 12) {
            ForEach(0..<5) { i in Text("\(i)") }
        }
        XCTAssertEqual(row.items.count, 5)
        let css = webLazyGridStyle(itemAxis: .vertical, tracks: webLazyGridTracks(row.gridItems),
                                   lineSpacing: resolveStackSpacing(row.spacing),
                                   cellAlignment: webAlignment(row.alignment))
        XCTAssertTrue(css.contains("grid-auto-flow: column; grid-template-rows: 24px 24px;"))
        XCTAssertTrue(css.contains("row-gap: 8px; column-gap: 12px;"))
        XCTAssertTrue(css.contains("justify-items: center; align-items: start;"))
    }

    // MARK: - Helpers

    private func style<D, C>(_ grid: LazyVGrid<D, C>) -> String {
        webLazyGridStyle(itemAxis: .horizontal, tracks: webLazyGridTracks(grid.gridItems),
                         lineSpacing: resolveStackSpacing(grid.spacing),
                         cellAlignment: webAlignment(grid.alignment))
    }
}
