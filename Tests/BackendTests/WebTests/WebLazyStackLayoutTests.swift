import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

// #296 on Web: lazy stacks apply `alignment` and `spacing` as VStack and
// HStack do. The DOM isn't available on macOS, so these check the items the
// renderer builds one element each for, their paths, and the stack's CSS;
// the DOM is checked in Chrome.

final class WebLazyStackLayoutTests: XCTestCase {
    private func feed(spacing: Int = 12) -> LazyVStack<LazyStackRow, AnyView> {
        LazyVStack(alignment: .leading, spacing: spacing) {
            ForEach(0..<3) { i in Text("row \(i)") }
        }
    }

    /// The CSS the renderer gives a lazy stack's container.
    private func style<D, C>(_ stack: LazyVStack<D, C>) -> String {
        webStackStyle(mainAxis: .vertical, spacing: resolveStackSpacing(stack.spacing),
                      alignItems: webCSSAlignItems(stack.alignment))
    }

    private func style<D, C>(_ stack: LazyHStack<D, C>) -> String {
        webStackStyle(mainAxis: .horizontal, spacing: resolveStackSpacing(stack.spacing),
                      alignItems: webCSSAlignItems(stack.alignment))
    }

    // MARK: - SwiftUI form

    /// One item, so one element, per ForEach element, each at its
    /// element's path: the same in every build of the parent, so a row's
    /// @State is kept across the parent's rebuilds.
    func testSwiftUIFormHasOneItemPerElementAtStablePaths() {
        let first = feed(), rebuilt = feed()
        XCTAssertEqual(first.items.count, 3)
        XCTAssertEqual(webLazyItemPaths(first.items), webLazyItemPaths(rebuilt.items))
        XCTAssertEqual(Set(webLazyItemPaths(first.items)).count, 3, "rows share a path")
    }

    // MARK: - Spacing

    func testSpacingIsTheGap() {
        XCTAssertTrue(style(feed(spacing: 12)).contains("gap: 12px;"))
    }

    func testDefaultSpacingIsTheStackDefault() {
        let stack = LazyVStack { ForEach(0..<2) { i in Text("\(i)") } }
        XCTAssertTrue(style(stack).contains("gap: \(resolveStackSpacing(stackDefaultSpacing))px;"))
    }

    func testDataInitializerHasNoSpacingAndIsCentered() {
        let stack = LazyVStack([1, 2]) { i in Text("\(i)") }
        XCTAssertTrue(style(stack).contains("gap: 0px;"))
        XCTAssertTrue(style(stack).contains("align-items: center;"))
        let row = LazyHStack([1, 2]) { i in Text("\(i)") }
        XCTAssertTrue(style(row).contains("gap: 0px;"))
        XCTAssertTrue(style(row).contains("align-items: center;"))
    }

    // MARK: - Alignment

    func testLazyVStackAlignment() {
        let cases: [(HorizontalAlignment, String)] = [(.leading, "flex-start"), (.center, "center"), (.trailing, "flex-end")]
        for (alignment, css) in cases {
            let stack = LazyVStack(alignment: alignment) { ForEach(0..<2) { i in Text("\(i)") } }
            XCTAssertTrue(style(stack).hasPrefix("display: flex; flex-direction: column;"))
            XCTAssertTrue(style(stack).contains("align-items: \(css);"), "\(alignment)")
        }
    }

    // MARK: - LazyHStack

    func testLazyHStackSpacingAndAlignment() {
        let cases: [(VerticalAlignment, String)] = [(.top, "flex-start"), (.center, "center"), (.bottom, "flex-end")]
        for (alignment, css) in cases {
            let stack = LazyHStack(alignment: alignment, spacing: 12) { ForEach(0..<2) { i in Text("\(i)") } }
            XCTAssertEqual(stack.items.count, 2)
            XCTAssertTrue(style(stack).hasPrefix("display: flex; flex-direction: row;"))
            XCTAssertTrue(style(stack).contains("gap: 12px;"))
            XCTAssertTrue(style(stack).contains("align-items: \(css);"), "\(alignment)")
        }
    }
}
