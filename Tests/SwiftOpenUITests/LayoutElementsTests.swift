import XCTest
@testable import SwiftOpenUI

/// The views a container lays out: every one, however its lists are nested,
/// styled or modified, and a modified GridRow's cells.
final class LayoutElementsTests: XCTestCase {
    /// `view` as text: its modifiers outside in, then its string.
    private func describe(_ view: any View) -> String {
        switch view {
        case let text as Text: return text.content
        case let span as any GridCellSpanProvider:
            func content<C: View>(_ v: C) -> any View { (v as! any SpanContent).spanned }
            return "span\(span.gridColumnSpan)(\(describe(content(view))))"
        case let modifier as any _DistributableModifierView:
            return "\(name(view))(\(describe(modifier._distributableContent)))"
        case let style as any _DistributableStyleView:
            return "\(name(view))(\(describe(style._styledContent)))"
        default: return name(view)
        }
    }

    private func name(_ view: any View) -> String {
        String(String(describing: type(of: view)).prefix { $0 != "<" })
    }

    private func elements<V: View>(keepingRows: Bool = false, @ViewBuilder _ content: () -> V) -> [String]? {
        let elements = layoutElements(of: content(), keepingRows: keepingRows)
        XCTAssertEqual(elements.map { Set($0.map(\.path)).count }, elements?.count, "each view has its own path")
        return elements?.map { describe($0.view) }
    }

    func testListsInsideLists() {
        XCTAssertEqual(elements { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") } }, ["a1", "b1", "a2", "b2"])
        XCTAssertEqual(elements { Text("x"); ForEach([1, 2, 3], id: \.self) { i in if i != 2 { Text("a\(i)") } } }, ["x", "a1", "a3"])
        XCTAssertEqual(elements { ForEach([1, 2], id: \.self) { i in ForEach([3, 4], id: \.self) { Text("\(i)\($0)") } } },
                       ["13", "14", "23", "24"])
        XCTAssertEqual(elements { ForEach([Int](), id: \.self) { _ in Text("a") } }, [])
    }

    func testSingleViewsAreNotSplit() {
        XCTAssertNil(elements { Text("a") })
        XCTAssertNil(elements { Text("a").bold() })
        XCTAssertNil(elements { VStack { Text("a"); Text("b") } })
        XCTAssertEqual(elements { ForEach([1, 2], id: \.self) { _ in HStack { Text("a"); Text("b") } } }, ["HStack", "HStack"])
    }

    func testModifiersAndStylesApplyToEachView() {
        XCTAssertEqual(elements { ForEach([1, 2], id: \.self) { i in Text("a\(i)"); Text("b\(i)") }.foregroundColor(.red) },
                       ["a1", "b1", "a2", "b2"].map { "ForegroundColorView(\($0))" })
        XCTAssertEqual(elements { Group { Text("a"); Text("b") }.bold().padding(4).font(.title) },
                       ["a", "b"].map { "FontModifiedView(PaddedView(BoldView(\($0))))" })
        XCTAssertEqual(elements { Text("x"); Group { Text("a"); Text("b") }.italic().fontWeight(.bold) },
                       ["x"] + ["a", "b"].map { "FontWeightView(ItalicView(\($0)))" })
    }

    /// `as?` looks through an Optional, and the `if` is still a list.
    func testModifiedViewInAnIfKeepsItsPath() {
        let shown = true
        func path<V: View>(@ViewBuilder _ content: () -> V) -> [ViewPath]? { layoutElements(of: content())?.map(\.path) }
        XCTAssertEqual(path { if shown { Text("a").bold() } }, path { if shown { Text("a") } })
        XCTAssertEqual(elements { if shown { Text("a").bold() } }, ["BoldView(a)"])
    }

    /// A modifier adds nothing to a path, so a view keeps its state.
    func testModifiersLeavePathsAlone() {
        let list = ForEach([1, 2], id: \.self) { i in Text("a"); if i == 1 { Text("b") } }
        let plain = layoutElements(of: list)?.map(\.path)
        XCTAssertEqual(plain?.count, 3)
        XCTAssertEqual(layoutElements(of: list.bold().padding(4))?.map(\.path), plain)
    }

    // MARK: - GridRow

    func testLooseGridRowGivesItsCells() {
        XCTAssertEqual(elements { GridRow { Text("a"); Text("b") }.padding(4); Text("c") }, ["PaddedView(a)", "PaddedView(b)", "c"])
        XCTAssertEqual(elements { ForEach([1, 2], id: \.self) { i in GridRow { Text("a\(i)"); Text("b\(i)") } } },
                       ["a1", "b1", "a2", "b2"])
    }

    /// The cells of each child of a Grid with `content`; nil for a child
    /// that isn't a row.
    private func rows<V: View>(@ViewBuilder _ content: () -> V) -> [[String]?] {
        let content = content()
        return (layoutElements(of: content, keepingRows: true)?.map(\.view) ?? [content])
            .map { gridRowCells(of: $0)?.map { describe($0.view) } }
    }

    func testModifiedRowsStayRows() {
        XCTAssertEqual(rows { GridRow { Text("a"); Text("b") }.padding(4).bold() },
                       [["a", "b"].map { "BoldView(PaddedView(\($0)))" }])
        XCTAssertEqual(rows { ForEach([1, 2], id: \.self) { i in GridRow { Text("a\(i)"); Text("b\(i)") } }.bold() },
                       [["BoldView(a1)", "BoldView(b1)"], ["BoldView(a2)", "BoldView(b2)"]])
        XCTAssertEqual(rows { GridRow { Text("a"); Text("b") }; HStack { Text("c"); Text("d") }.bold(); Text("e") },
                       [["a", "b"], nil, nil])
    }

    /// A cell keeps its span under a modifier, its own or the row's.
    func testModifiedCellsKeepTheirSpan() {
        XCTAssertEqual(rows { GridRow { Text("a").gridCellColumns(2); Text("b") }.padding(4) },
                       [["span2(PaddedView(span2(a)))", "PaddedView(b)"]])
        XCTAssertEqual(rows { GridRow { Text("a").gridCellColumns(3).bold(); Text("b").gridCellColumns(2) } },
                       [["span3(BoldView(span3(a)))", "span2(b)"]])
    }

    func testRowCellsKeepTheirPaths() {
        let row = GridRow { Text("a"); ForEach([1, 2], id: \.self) { Text("\($0)") } }
        let plain = gridRowCells(of: row)?.map(\.path)
        XCTAssertEqual(plain?.count, 3)
        XCTAssertEqual(gridRowCells(of: row.padding(4).bold())?.map(\.path), plain)
    }
}

private protocol SpanContent { var spanned: any View { get } }
extension GridCellSpanView: SpanContent { var spanned: any View { content } }
