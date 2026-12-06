import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

// #246: in a precision-layout stack (only text, button and divider
// children), Compose draws each child at the size Swift estimates. A button
// was a fixed 100 × 48 dp, so a longer label wrapped and was cut off. A
// button is now estimated from its label as a Material 3 Button: 9 dp a
// character (twice that for a wide character) plus 24 dp padding on each
// side, at least 58 dp wide, 48 dp high.

final class AndroidButtonSizeTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    // MARK: - The estimate

    func testShortLabels() {
        XCTAssertEqual(androidEstimatedButtonSize(label: "A+"), ViewSize(width: 66, height: 48))
        // Below Material's minimum width.
        XCTAssertEqual(androidEstimatedButtonSize(label: "−"), ViewSize(width: 58, height: 48))
        XCTAssertEqual(androidEstimatedButtonSize(label: ""), ViewSize(width: 58, height: 48))
    }

    func testLongLabels() {
        XCTAssertEqual(androidEstimatedButtonSize(label: "Focus Name"), ViewSize(width: 138, height: 48))
        XCTAssertEqual(androidEstimatedButtonSize(label: "Increment (triggers rebuild)"),
                       ViewSize(width: 300, height: 48))
    }

    func testNonASCIILabels() {
        // An accented Latin letter is one character wide.
        XCTAssertEqual(androidEstimatedButtonSize(label: "Café").width, 84)
        // CJK, kana, Hangul and emoji are two.
        XCTAssertEqual(androidEstimatedButtonSize(label: "保存").width, 84)
        XCTAssertEqual(androidEstimatedButtonSize(label: "すべて消去").width, 138)
        XCTAssertEqual(androidEstimatedButtonSize(label: "저장").width, 84)
        XCTAssertEqual(androidEstimatedButtonSize(label: "👍 OK").width, 93)
    }

    // MARK: - In a stack (no new symbols: these also run on develop)

    /// A precision-layout row gives each button its label's width, side by side.
    func testLongLabelButtonsGetTheirEstimatedWidths() throws {
        let node = androidRenderView(HStack(spacing: 8) {
            Button("Focus Name") {}
            Button("Focus Email") {}
        })
        XCTAssertNotNil(node.layout, "text-label buttons keep the precision layout")
        let layouts = node.children.map { $0.layout ?? [:] }
        XCTAssertEqual(layouts.map { $0["width"] }, [138, 147])
        XCTAssertEqual(layouts.map { $0["height"] }, [48, 48])
        XCTAssertEqual(layouts.map { $0["x"] }, [0, 146])
        XCTAssertEqual(node.layout?["width"], 293)
    }

    /// A column of buttons and text is as wide as its widest button.
    func testColumnIsAsWideAsItsWidestButton() {
        let node = androidRenderView(VStack {
            Text("A: 0")
            Button("A+") {}
        })
        XCTAssertEqual(node.children[1].layout?["width"], 66)
        XCTAssertEqual(node.layout?["width"], 66)
    }

    /// A button whose label isn't text can't be estimated: its stack falls
    /// back to Compose.
    func testNonTextLabelButtonFallsBackToCompose() {
        let node = androidRenderView(HStack {
            Text("Rows")
            Button(action: {}) {
                HStack {
                    Text("Add")
                    Text("Row")
                }
            }
        })
        XCTAssertNil(node.props["label"])
        XCTAssertNil(node.layout, "a stack with a non-text-label button uses the Compose layout")
        XCTAssertTrue(node.children.allSatisfy { $0.layout == nil })
    }
}
