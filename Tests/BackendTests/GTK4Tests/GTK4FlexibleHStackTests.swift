import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Tests for the GTK4 flexible-HStack equal division, now done by the stack
/// space layout (`gtkStackAssignLengths`, shared by the allocate and
/// height-for-width measure callbacks). The SwiftUI cases from #131 are in
/// GTK4StackSpaceDistributionTests.
///
/// See docs/proposals/gtk4-flexible-hstack-layout.md.
final class GTK4FlexibleHStackTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    private func requireGTK() throws {
        if gtk_is_initialized() == 0 {
            throw XCTSkip("GTK could not be initialized (no display)")
        }
    }

    private func box(_ view: some View) -> UnsafeMutablePointer<GtkWidget> {
        widgetFromOpaque(gtkRenderView(view))
    }

    // MARK: - Widget-level distribution

    func testTwoFlexibleGetEqualWidthsDespiteUnequalContent() throws {
        try requireGTK()
        // Two flexible children whose content naturals differ wildly but are
        // shrinkable (ellipsizing, like the drop-zone path). GtkBox would
        // give the long one more; equal-division gives them the same. (Non-
        // shrinkable content correctly keeps its minimum — that's the
        // waterfall's job, covered by the pure tests above.)
        let hstack = HStack(spacing: 0) {
            Text("x").lineLimit(1).frame(maxWidth: .infinity)
            Text("a considerably longer label than the other")
                .lineLimit(1).frame(maxWidth: .infinity)
        }
        let assign = gtkStackAssignLengths(box: box(hstack), horizontal: true, total: 400, spacing: 0)
        XCTAssertEqual(assign.count, 2)
        XCTAssertLessThanOrEqual(abs(assign[0].length - assign[1].length), 1,
                                 "two flexible children must get equal widths (±1px)")
        XCTAssertEqual(assign[0].length + assign[1].length, 400,
                       "flexible widths must consume the full container")
    }

    func testFixedSiblingTakesNaturalFlexibleSplitRemainder() throws {
        try requireGTK()
        // Fixed label between/around two flexible children: fixed keeps its
        // natural width, the two flexible split the remainder equally.
        let hstack = HStack(spacing: 0) {
            Text("FIXED")
            Text("x").frame(maxWidth: .infinity)
            Text("y").frame(maxWidth: .infinity)
        }
        let assign = gtkStackAssignLengths(box: box(hstack), horizontal: true, total: 500, spacing: 0)
        XCTAssertEqual(assign.count, 3)
        XCTAssertGreaterThan(assign[0].length, 0, "fixed child keeps a natural width")
        XCTAssertLessThan(assign[0].length, 200, "fixed child is not stretched")
        XCTAssertLessThanOrEqual(abs(assign[1].length - assign[2].length), 1,
                                 "the two flexible children split the remainder equally")
        XCTAssertEqual(assign[0].length + assign[1].length + assign[2].length, 500)
    }

    func testSpacerKeepsItsMinimumBetweenFlexibleChildren() throws {
        try requireGTK()
        // #131: SwiftUI serves the flexible children first; a Spacer between
        // them keeps its 8 (it used to join an equal three-way split).
        let hstack = HStack(spacing: 0) {
            Text("x").frame(maxWidth: .infinity)
            Spacer()
            Text("y").frame(maxWidth: .infinity)
        }
        let assign = gtkStackAssignLengths(box: box(hstack), horizontal: true, total: 300, spacing: 0)
        XCTAssertEqual(assign.map(\.length), [146, 8, 146])
    }
}
