import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// #130: `.truncationMode(.middle)` cuts one line as "prefix…suffix".
/// #118: `.border` is drawn over the view without changing its size.
final class WebTruncationBorderTests: XCTestCase {

    private let line = "A long single line of text that does not fit"

    /// The first half (rounded down) and the last half, without the spaces
    /// next to the "…".
    func testMiddleTruncated() {
        XCTAssertEqual(webMiddleTruncated(line, keeping: 23), "A long sing…does not fit")
        XCTAssertEqual(webMiddleTruncated("abcdef", keeping: 4), "ab…ef")
        XCTAssertEqual(webMiddleTruncated("abcdef", keeping: 3), "a…ef")
        XCTAssertEqual(webMiddleTruncated("ab cd", keeping: 4), "ab…cd")
        XCTAssertEqual(webMiddleTruncated("abcdef", keeping: 0), "…")
        XCTAssertEqual(webMiddleTruncated("abc", keeping: 3), "abc")
        XCTAssertEqual(webMiddleTruncated("abc", keeping: 99), "abc")
    }

    /// Cuts by Character, so a multi-scalar character stays whole.
    func testMiddleTruncatedKeepsCharactersWhole() {
        XCTAssertEqual(webMiddleTruncated("👍🏽bcde👨‍👩‍👧", keeping: 2), "👍🏽…👨‍👩‍👧")
    }

    /// A measurer that fits up to `limit` characters, standing in for the
    /// browser's width check.
    private func fitting(_ limit: Int) -> (String) -> Bool {
        { $0.count <= limit }
    }

    func testFitMiddleKeepsTextThatFits() {
        XCTAssertEqual(webFitMiddle("short", fits: fitting(10)), "short")
        XCTAssertEqual(webFitMiddle("", fits: fitting(0)), "")
    }

    /// The handoff's example: a 150 pt line holds about 24 characters.
    func testFitMiddleFindsTheLongestCut() {
        XCTAssertEqual(webFitMiddle(line, fits: fitting(24)), "A long sing…does not fit")
        let cut = webFitMiddle(line, fits: fitting(12))
        XCTAssertLessThanOrEqual(cut.count, 12)
        XCTAssertEqual(cut, "A lon…ot fit")
    }

    /// Nothing fits: just the ellipsis.
    func testFitMiddleWhenNothingFits() {
        XCTAssertEqual(webFitMiddle(line, fits: fitting(0)), "…")
    }

    /// The search measures O(log n) candidates, not every length.
    func testFitMiddleMeasuresLogarithmically() {
        var calls = 0
        _ = webFitMiddle(String(repeating: "x", count: 1000)) { calls += 1; return $0.count <= 300 }
        XCTAssertLessThanOrEqual(calls, 12)
    }

    /// An outline inside the frame: no CSS border, which would grow the box
    /// and move the content in.
    func testBorderCSSTakesNoSpace() {
        let css = webBorderCSS(width: 2, color: "rgb(255, 0, 0)")
        XCTAssertEqual(css, "outline: 2px solid rgb(255, 0, 0); outline-offset: -2px;")
        XCTAssertFalse(css.contains("border"))
    }
}
