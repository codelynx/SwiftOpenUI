import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

final class WebTextFormattingTests: XCTestCase {

    // MARK: - LineLimitView

    func testLineLimitOneCSS() {
        let css = webLineLimitCSS(1)
        XCTAssertTrue(css.contains("white-space: nowrap"), "lineLimit(1) should set nowrap")
        XCTAssertTrue(css.contains("overflow: hidden"), "lineLimit(1) should set overflow hidden")
    }

    func testLineLimitNilCSS() {
        let css = webLineLimitCSS(nil)
        XCTAssertTrue(css.contains("white-space: normal"), "lineLimit(nil) should set normal wrapping")
    }

    func testLineLimitMultiLineCSS() {
        let css = webLineLimitCSS(3)
        XCTAssertTrue(css.contains("-webkit-line-clamp: 3"), "lineLimit(3) should set line-clamp to 3")
        XCTAssertTrue(css.contains("-webkit-box-orient: vertical"), "lineLimit(3) should set box-orient")
        XCTAssertTrue(css.contains("overflow: hidden"), "lineLimit(3) should set overflow hidden")
    }

    func testLineLimitTwoCSS() {
        let css = webLineLimitCSS(2)
        XCTAssertTrue(css.contains("-webkit-line-clamp: 2"))
    }

    /// Inside a one-line limit, which sets nowrap (#647).
    func testLineLimitOfMoreLinesWraps() {
        XCTAssertTrue(webLineLimitCSS(2).contains("white-space: normal"))
        XCTAssertFalse(webLineLimitCSS(1).contains("white-space: normal"))
    }

    /// On the text itself, in a view that fills its space (#650).
    func testLineLimitOnTheText() {
        XCTAssertTrue(webExpandingLineLimitCSS(1, multiline: false).hasPrefix("display: block; white-space: nowrap;"))
        XCTAssertEqual(webExpandingLineLimitCSS(2, multiline: false), webLineLimitCSS(2))
        // It keeps its own line breaks.
        XCTAssertTrue(webExpandingLineLimitCSS(1, multiline: true).contains("-webkit-line-clamp: 1"))
        XCTAssertTrue(webExpandingLineLimitCSS(2, multiline: true).hasSuffix("white-space: pre-line;"))
        XCTAssertEqual(webExpandingLineLimitCSS(nil, multiline: true), "")
    }

    // MARK: - Settings that undo one further out (#647)

    func testDecorationsSetVariablesTheTextsRead() {
        for name in ["underline", "strikethrough"] {
            XCTAssertTrue(webDecorationStyles.contains("[data-\(name)=\"false\"] { --swiftopenui-\(name): ; }"))
            XCTAssertTrue(webDecorationStyles.contains("var(--swiftopenui-\(name),)"))
        }
    }

    func testTextCaseNilUndoesOneFurtherOut() {
        XCTAssertEqual(webTextTransform(nil), "none")
        XCTAssertEqual(webTextTransform(.uppercase), "uppercase")
        XCTAssertEqual(webTextTransform(.lowercase), "lowercase")
    }

    // MARK: - TruncationModeView

    func testTruncationModeTailCSS() {
        let view = Text("Hello").truncationMode(.tail)
        XCTAssertEqual(view.mode, .tail)
        // Tail truncation uses text-overflow: ellipsis
        // Verified by CSS string in webCreateElement
    }

    func testTruncationModeHeadCSS() {
        let view = Text("Hello").truncationMode(.head)
        XCTAssertEqual(view.mode, .head)
        // Head truncation uses direction: rtl hack
    }

    func testTruncationModeMiddleFallsBackToTail() {
        let view = Text("Hello").truncationMode(.middle)
        XCTAssertEqual(view.mode, .middle)
        // Middle truncation falls back to tail (no native CSS support)
    }

    // MARK: - LineSpacingView

    func testLineSpacingStoresValue() {
        let view = Text("Hello").lineSpacing(8.0)
        XCTAssertEqual(view.spacing, 8.0)
        // CSS: line-height: calc(1em + 8.0px)
    }

    func testLineSpacingZero() {
        let view = Text("Hello").lineSpacing(0)
        XCTAssertEqual(view.spacing, 0)
    }

    // MARK: - MultilineTextAlignmentView

    func testMultilineAlignmentLeading() {
        let view = Text("Hello").multilineTextAlignment(.leading)
        XCTAssertEqual(view.alignment, .leading)
        // CSS: text-align: left
    }

    func testMultilineAlignmentCenter() {
        let view = Text("Hello").multilineTextAlignment(.center)
        XCTAssertEqual(view.alignment, .center)
        // CSS: text-align: center
    }

    func testMultilineAlignmentTrailing() {
        let view = Text("Hello").multilineTextAlignment(.trailing)
        XCTAssertEqual(view.alignment, .trailing)
        // CSS: text-align: right
    }

    // MARK: - CSS helper verification

    func testLineLimitCSSHelperIsAccessible() {
        // Verify the helper function is public/internal and callable
        let css1 = webLineLimitCSS(1)
        let cssNil = webLineLimitCSS(nil)
        let css5 = webLineLimitCSS(5)
        XCTAssertFalse(css1.isEmpty)
        XCTAssertFalse(cssNil.isEmpty)
        XCTAssertFalse(css5.isEmpty)
    }

    // MARK: - Modifier chaining

    func testChainedModifiers() {
        let view = Text("Hello")
            .lineLimit(2)
            .truncationMode(.tail)
            .lineSpacing(4.0)
            .multilineTextAlignment(.center)

        XCTAssertEqual(view.alignment, .center)
        XCTAssertEqual(view.content.spacing, 4.0)
        XCTAssertEqual(view.content.content.mode, .tail)
        XCTAssertEqual(view.content.content.content.lineLimit, 2)
    }

    // MARK: - Line breaks

    func testNewlineKeepsLineBreaks() {
        XCTAssertEqual(webTextWhiteSpace("A\nB"), "pre-line")
        XCTAssertNil(webTextWhiteSpace("A long line that only wraps"))
    }

    /// One line of a multiline Text is a clamp ("First line…"), not nowrap.
    func testLineLimitOneOfMultilineTextClamps() {
        let css = webLineLimitCSS(1, multiline: true)
        XCTAssertTrue(css.contains("-webkit-line-clamp: 1"))
        XCTAssertFalse(css.contains("nowrap"))
        XCTAssertTrue(webLineLimitCSS(1).contains("nowrap"))
    }

    /// A single line that doesn't fit ends in "…", as in SwiftUI.
    func testLineLimitOneEndsInEllipsis() {
        XCTAssertTrue(webLineLimitCSS(1).contains("text-overflow: ellipsis"))
    }

    /// The line's container may be narrower than the line (down to 0), so a
    /// frame or stack around it keeps its width and the line is cut.
    func testShrinkableLineCanShrinkBelowItsContent() {
        XCTAssertTrue(webShrinkableLineCSS.contains("minmax(0, max-content)"))
    }
}
