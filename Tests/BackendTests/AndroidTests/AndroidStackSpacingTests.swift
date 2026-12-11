import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// A VStack with default spacing picks each gap from its neighbors, as
/// SwiftUI does (#414, `defaultStackSpacing`): text-like neighbors touch
/// (0), every other pair is 8. An explicit `spacing:` and any HStack keep
/// one gap.
final class AndroidStackSpacingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    private func gaps<V: View>(_ view: V) -> String? {
        androidRenderView(view).props["gaps"]
    }

    func testTextsTouch() {
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b") }), "0")
    }

    func testTextNextToOtherViewsIs8() {
        XCTAssertEqual(gaps(VStack { Text("a"); Color.red }), "8")
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").padding() }), "8")
        XCTAssertEqual(gaps(VStack { Text("a"); Button("b") {} }), "8")
    }

    func testWrappersKeepTheirContentsEdge() {
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").frame(width: 50) }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").font(.title) }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").foregroundColor(.red) }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").background(Color.red) }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").background(Text("x")) }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); Text("b").border(Color.red) }), "0")
    }

    func testARealZStackIsOther() {
        XCTAssertEqual(gaps(VStack { Text("a"); ZStack { Text("b") } }), "8")
    }

    func testNestedStacksOfTextsTouch() {
        XCTAssertEqual(gaps(VStack { VStack { Text("a"); Text("b") }; VStack { Text("c") } }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); HStack { Text("b"); Text("c") } }), "0")
        XCTAssertEqual(gaps(VStack { Text("a"); HStack { Text("b"); Color.red } }), "8")
    }

    func testNoGapBesideASpacer() {
        XCTAssertEqual(gaps(VStack { Text("a"); Spacer(); Text("b") }), "0,0")
        // A VStack whose edge is a Spacer counts as other.
        XCTAssertEqual(gaps(VStack { Text("a"); VStack { Spacer(); Text("b") } }), "8")
    }

    func testExplicitSpacingAndHStackKeepOneGap() {
        let explicit = androidRenderView(VStack(spacing: 8) { Text("a"); Text("b") })
        XCTAssertNil(explicit.props["gaps"])
        XCTAssertEqual(explicit.props["spacing"], "8")
        let row = androidRenderView(HStack { Text("a"); Text("b") })
        XCTAssertNil(row.props["gaps"])
        XCTAssertEqual(row.props["spacing"], "8")
    }

    /// Swift lays out a stack of texts itself (precision layout): the
    /// second text sits right under the first.
    func testPrecisionLayoutUsesTheGaps() throws {
        let node = androidRenderView(VStack { Text("a"); Text("b"); Button("c") {} })
        XCTAssertEqual(node.props["gaps"], "0,8")
        let a = try XCTUnwrap(node.children[0].layout), b = try XCTUnwrap(node.children[1].layout)
        let c = try XCTUnwrap(node.children[2].layout)
        XCTAssertEqual(b["y"], (a["y"] ?? 0) + (a["height"] ?? 0))
        XCTAssertEqual(c["y"], (b["y"] ?? 0) + (b["height"] ?? 0) + 8)
    }

    /// An `if` that's false leaves no gap of its own.
    func testEmptyChildrenAreSkipped() {
        let show = false
        XCTAssertEqual(gaps(VStack { Text("a"); if show { Text("x") }; Text("b") }), "0")
    }
}
