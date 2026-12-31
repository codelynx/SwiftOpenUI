import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// How an expanding child (a ScrollView, or a stack containing one) is sized
/// in a CSS flex container on Web.
final class WebFlexTests: XCTestCase {

    func testAttributeRoundTrip() {
        for axes: SwiftOpenUI.Axis in [[], .horizontal, .vertical, [.horizontal, .vertical]] {
            XCTAssertEqual(webFlexAxes(fromAttribute: webFlexAttributeValue(axes)), axes)
        }
        XCTAssertNil(webFlexAttributeValue([]))
        XCTAssertEqual(webFlexAttributeValue([.horizontal, .vertical]), "hv")
    }

    func testNoAxesAddsNoCSS() {
        XCTAssertTrue(webFlexChildCSS([], mainAxis: .horizontal).isEmpty)
    }

    func testMainAxisGrows() {
        let css = webFlexChildCSS(.horizontal, mainAxis: .horizontal)
        XCTAssertEqual(css.map(\.property), ["flex", "min-width"])
        XCTAssertEqual(css.map(\.value), ["1e6 1 0", "0"])
    }

    /// A cross size such as a Color's 100% is reset so the stretch applies.
    func testCrossAxisStretches() {
        let css = webFlexChildCSS(.horizontal, mainAxis: .vertical)
        XCTAssertEqual(css.map(\.property), ["align-self", "width", "min-width"])
        XCTAssertEqual(css.map(\.value), ["stretch", "auto", "0"])
    }

    /// SimplePaint's 2-axis ScrollView in an HStack: grows in width, stretches in height.
    func testBothAxesInARow() {
        let css = webFlexChildCSS([.horizontal, .vertical], mainAxis: .horizontal)
        XCTAssertEqual(css.map(\.property), ["flex", "min-width", "align-self", "height", "min-height"])
    }

    /// A child keeps its own minimum (a frame's minWidth) on both axes.
    func testOwnMinimumIsKept() {
        let css = webFlexChildCSS([.horizontal, .vertical], mainAxis: .horizontal,
                                  minWidth: 40, minHeight: 20.5)
        XCTAssertEqual(css.first { $0.property == "min-width" }?.value, "40px")
        XCTAssertEqual(css.first { $0.property == "min-height" }?.value, "20.5px")
    }
}

/// A Spacer grows along its stack, no shorter than its minimum length.
final class WebSpacerFlexTests: XCTestCase {

    func testSpacerInARow() {
        let css = webSpacerChildCSS(minLength: 8, mainAxis: .horizontal)
        XCTAssertEqual(css.map(\.property), ["flex", "min-width"])
        XCTAssertEqual(css.map(\.value), ["1 1 0", "8px"])
    }

    func testSpacerInAColumnWithZeroMinimum() {
        let css = webSpacerChildCSS(minLength: 0, mainAxis: .vertical)
        XCTAssertEqual(css.map(\.property), ["flex", "min-height"])
        XCTAssertEqual(css.map(\.value), ["1 1 0", "0"])
    }

    /// #131: a flexible child outweighs a Spacer by 10^6, so the Spacer keeps
    /// its minimum while the child grows (Color 252, Spacer 8 in
    /// mixed-fixed-flexible-hstack), and takes the rest only once the child is
    /// capped. Each layoutPriority rank is another 10^6.
    func testFlexibleChildOutweighsSpacer() {
        XCTAssertEqual(webSpacerFlexGrow, "1")
        XCTAssertEqual(webFlexGrow(priorityRank: 0), "1e6")
        XCTAssertEqual(webFlexGrow(priorityRank: 1), "1e12")
        XCTAssertEqual(webFlexGrow(priorityRank: 9), "1e36", "capped so it fits a float")
    }

    /// Case 10: Color.layoutPriority(1); Color; Spacer: the first ranks above.
    func testPriorityRanks() {
        XCTAssertEqual(webPriorityRanks([1, 0]), [1, 0])
        XCTAssertEqual(webPriorityRanks([-1, 0, 5, 0]), [0, 1, 2, 1])
        XCTAssertEqual(webPriorityRanks([]), [])
    }

    /// VStack { Text; Spacer; Text; Spacer; Spacer; Text } (unequal-flex-spacers):
    /// each gap beside a Spacer is cancelled once, on the Spacer's side.
    func testGapsBesideSpacersAreCancelledOnce() {
        let margins = webSpacerGapMargins(isSpacer: [false, true, false, true, true, false], gap: 8)
        XCTAssertEqual(margins.map(\.start), [0, -8, 0, -8, -8, 0])
        XCTAssertEqual(margins.map(\.end), [0, -8, 0, 0, -8, 0])
    }

    func testNoSpacersOrNoGapLeavesMarginsAlone() {
        XCTAssertTrue(webSpacerGapMargins(isSpacer: [false, false], gap: 8).allSatisfy { $0 == (0, 0) })
        XCTAssertTrue(webSpacerGapMargins(isSpacer: [false, true, false], gap: 0).allSatisfy { $0 == (0, 0) })
    }
}

/// The window (#app) centers a top-level view that doesn't expand, and lets
/// one that does fill it (as on Win32 and GTK).
final class WebRootContainerTests: XCTestCase {

    /// HelloWorld's padded Text sits in the middle of the window.
    func testCentersOnBothAxes() {
        XCTAssertTrue(webRootContainerCSS.contains("display: flex"))
        XCTAssertTrue(webRootContainerCSS.contains("flex-direction: column"))
        XCTAssertTrue(webRootContainerCSS.contains("align-items: safe center"))
        XCTAssertTrue(webRootContainerCSS.contains("justify-content: safe center"))
    }

    /// An expanding view still fills: in the column, its main-axis flex and
    /// its cross-axis stretch override the centering.
    func testExpandingRootStillFills() {
        let css = webFlexChildCSS([.horizontal, .vertical], mainAxis: .vertical)
        XCTAssertTrue(css.contains { $0 == ("flex", "\(webFlexGrow(priorityRank: 0)) 1 0") })
        XCTAssertTrue(css.contains { $0 == ("align-self", "stretch") })
    }
}

/// A NavigationStack's page, a TabView's tab and a NavigationSplitView's
/// detail center their view on each axis where it doesn't expand, as
/// SwiftUI does (macOS 27.2.1, 400x600 window: a VStack of two Texts sits
/// in the middle of each).
final class WebContentAreaTests: XCTestCase {

    private func assertCenters(_ css: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(css.contains(webRootContainerCSS), css, file: file, line: line)
    }

    func testNavigationStackContentCenters() {
        assertCenters(webNavigationContentCSS)
        // It takes the height left below the bar.
        XCTAssertTrue(webNavigationContentCSS.hasPrefix("flex: 1;"))
    }

    func testTabPanelCenters() {
        assertCenters(webTabPanelCSS(active: true))
        XCTAssertTrue(webTabPanelCSS(active: true).hasPrefix("flex: 1 0 auto;"))
        XCTAssertEqual(webTabPanelCSS(active: false), "display: none;")
    }

    func testSplitDetailCenters() {
        assertCenters(webSplitDetailCSS)
        XCTAssertTrue(webSplitDetailCSS.contains("overflow: auto"))
    }

    /// Content that expands still fills the area: a VStack ending in a
    /// Spacer takes the full height (and stays centered across), a Color
    /// takes both axes.
    func testExpandingContentStillFills() {
        let vertical = webFlexChildCSS(.vertical, mainAxis: .vertical)
        XCTAssertTrue(vertical.contains { $0.property == "flex" && !$0.value.hasPrefix("0") })
        XCTAssertFalse(vertical.contains { $0.property == "align-self" })
        let both = webFlexChildCSS([.horizontal, .vertical], mainAxis: .vertical)
        XCTAssertTrue(both.contains { $0.property == "flex" && !$0.value.hasPrefix("0") })
        XCTAssertTrue(both.contains { $0 == ("align-self", "stretch") })
    }
}

/// Views that take the space offered, as in SwiftUI (macOS 27.2.1, 400x600
/// window): List, GeometryReader and a layout-sized Canvas fill the window,
/// a NavigationStack page, the rest of a VStack below a 100pt Color, and the
/// rest of an HStack beside a 100pt Color. A Form doesn't: it takes its
/// content's size, so it isn't marked.
final class WebExpandingViewTests: XCTestCase {

    func testListExpandsOnBothAxes() {
        XCTAssertEqual(webFlexAttributeValue(webListFlexAxes), "hv")
    }

    /// Once flex limits its height, rows beyond it scroll inside the List
    /// (as SwiftUI's do) rather than being clipped.
    func testListScrollsWithinItsSpace() {
        XCTAssertTrue(webListCSS.contains("overflow: auto"))
        XCTAssertFalse(webListCSS.contains("overflow: hidden"))
    }

    func testGeometryReaderExpandsOnBothAxes() {
        XCTAssertEqual(webFlexAttributeValue(webGeometryReaderFlexAxes), "hv")
    }

    func testLayoutSizedCanvasExpandsOnBothAxes() {
        XCTAssertEqual(webFlexAttributeValue(webCanvasFlexAxes(usesLayoutSize: true)), "hv")
        // The bitmap size mustn't feed back into the layout.
        XCTAssertTrue(webLayoutSizedCanvasCSS.contains("position: absolute"))
        XCTAssertTrue(webLayoutSizedCanvasWrapperCSS.contains("position: relative"))
    }

    /// Canvas(width:height:) (SimplePaint) keeps its fixed size.
    func testFixedSizeCanvasDoesNotExpand() {
        XCTAssertNil(webFlexAttributeValue(webCanvasFlexAxes(usesLayoutSize: false)))
        XCTAssertFalse(Canvas(width: 200, height: 100) { _, _, _ in }.usesLayoutSize)
        XCTAssertTrue(Canvas { _, _ in }.usesLayoutSize)
    }
}

/// LinearGradient and RadialGradient take the space offered, as a Color does
/// (SwiftUI, macOS 27.2.1, 400x600 window: the window; the rest of a VStack
/// below a 100pt Color; the rest of an HStack beside one; a 200x120 frame).
final class WebGradientTests: XCTestCase {

    func testGradientsExpandOnBothAxes() {
        XCTAssertEqual(webFlexAttributeValue(webGradientFlexAxes), "hv")
    }

    /// No fixed minimum: a gradient as a background takes its content's
    /// size (a padded Text: 63x48), and in a frame the frame's.
    func testGradientHasNoMinimumSize() {
        let css = webGradientCSS(background: "linear-gradient(90deg, red, blue)")
        XCTAssertFalse(css.contains("min-height"))
        XCTAssertTrue(css.contains("width: 100%; height: 100%;"))
        XCTAssertTrue(css.hasSuffix(" background: linear-gradient(90deg, red, blue);"))
        XCTAssertEqual(webGradientCSS(background: nil), "width: 100%; height: 100%;")
    }
}

/// Which axes a ScrollView expands on, from its scroll axes and its content.
final class WebScrollViewFlexTests: XCTestCase {

    /// Narrow content: a vertical ScrollView hugs its width, as on macOS
    /// (scenario_scrollViewVerticalFixedFrame).
    func testVerticalScrollViewHugsNarrowContent() {
        XCTAssertEqual(webScrollViewFlexAxes(scrollAxes: .vertical, contentAxes: []), .vertical)
        XCTAssertEqual(webScrollViewFlexAxes(scrollAxes: .vertical, contentAxes: .vertical), .vertical)
    }

    /// A LazyVStack or a .frame(maxWidth: .infinity) inside makes it as
    /// wide as offered.
    func testVerticalScrollViewTakesWidthOfWideContent() {
        XCTAssertEqual(webScrollViewFlexAxes(scrollAxes: .vertical, contentAxes: .horizontal),
                       [.horizontal, .vertical])
    }

    /// A LazyHGrid inside a horizontal ScrollView makes it as tall as offered.
    func testHorizontalScrollViewTakesHeightOfTallContent() {
        XCTAssertEqual(webScrollViewFlexAxes(scrollAxes: .horizontal, contentAxes: []), .horizontal)
        XCTAssertEqual(webScrollViewFlexAxes(scrollAxes: .horizontal, contentAxes: .vertical),
                       [.horizontal, .vertical])
    }

    func testTwoAxisScrollViewExpandsOnBoth() {
        XCTAssertEqual(webScrollViewFlexAxes(scrollAxes: [.horizontal, .vertical], contentAxes: []),
                       [.horizontal, .vertical])
    }
}


/// A Slider takes the width offered, as in SwiftUI (macOS 27.2.1): in
/// HStack { Slider; Text("50").frame(width: 32) } it fills the row up to the
/// Text, rather than keeping the browser's 135px default.
final class WebSliderFlexTests: XCTestCase {

    func testSliderExpandsHorizontallyOnly() {
        XCTAssertEqual(webSliderFlexAxes, .horizontal)
    }

    /// Beside a fixed-width Text in an HStack, the Slider grows into the rest
    /// of the row and may shrink below its default width.
    func testSliderGrowsAlongARow() {
        let css = webFlexChildCSS(webSliderFlexAxes, mainAxis: .horizontal)
        XCTAssertEqual(css.map(\.property), ["flex", "min-width"])
        XCTAssertEqual(css.map(\.value), ["1e6 1 0", "0"])
    }

    /// In a VStack it spans the column's width and keeps its own height.
    func testSliderStretchesAcrossAColumn() {
        let css = webFlexChildCSS(webSliderFlexAxes, mainAxis: .vertical)
        XCTAssertEqual(css.map(\.property), ["align-self", "width", "min-width"])
        XCTAssertFalse(css.contains { $0.property == "flex" })
    }

    /// Sized by its content, a GeometryReader would be rebuilt and resized
    /// again without end.
    func testGeometryReaderIsNotSizedByItsContent() {
        XCTAssertTrue(webGeometryReaderCSS.contains("contain: size;"))
        XCTAssertTrue(webGeometryReaderCSS.contains("contain-intrinsic-size: 10px;"))
    }

    func testOverlayWithItsOwnSizeIsAligned() {
        XCTAssertEqual(webOverlayCSS(.center, fills: []),
                       "position: absolute; left: 50%; top: 50%; transform: translate(-50%, -50%);")
        XCTAssertEqual(webOverlayCSS(.bottomTrailing, fills: []), "position: absolute; right: 0; bottom: 0;")
        XCTAssertEqual(webOverlayCSS(.top, fills: []),
                       "position: absolute; left: 50%; top: 0; transform: translate(-50%, 0);")
    }

    /// A Color or GeometryReader over a view covers it; a maximum size keeps
    /// it at its alignment.
    func testExpandingOverlayFillsItsContent() {
        XCTAssertEqual(webOverlayCSS(.topTrailing, fills: [.horizontal, .vertical]),
                       "position: absolute; left: 0; right: 0; margin-left: auto; top: 0; bottom: 0; margin-bottom: auto;")
        XCTAssertEqual(webOverlayCSS(.bottom, fills: .horizontal),
                       "position: absolute; left: 0; right: 0; margin-left: auto; margin-right: auto; bottom: 0;")
    }
}
