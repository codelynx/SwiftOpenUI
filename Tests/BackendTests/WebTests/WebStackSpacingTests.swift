import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// SwiftUI's default stack spacing per pair of neighbors, as Web applies it
/// (`defaultStackSpacing`, #409's macOS fixtures): text-like neighbors in a
/// VStack touch, every other pair is 8, and an explicit spacing or an HStack
/// keeps one gap. The rule runs here on the view tree; in the browser it runs
/// on the DOM, whose elements carry the same roles.
final class WebStackSpacingTests: XCTestCase {

    func testTextOverTextTouches() {
        XCTAssertEqual(gaps(VStack { Text("A"); Text("B") }), [0])
    }

    func testTextOverColorIs8() {
        XCTAssertEqual(gaps(VStack { Text("Label"); Color.blue.frame(width: 40, height: 20) }), [8])
    }

    /// Padding hides the text edge.
    func testTextOverPaddedTextIs8() {
        XCTAssertEqual(gaps(VStack { Text("A"); Text("B").padding(4) }), [8])
    }

    /// A background keeps its content's edge.
    func testTextOverBackgroundTextTouches() {
        XCTAssertEqual(gaps(VStack { Text("A"); Text("B").background(Color.yellow) }), [0])
    }

    func testNestedVStacksOfTextTouch() {
        XCTAssertEqual(gaps(VStack {
            VStack { Text("A"); Text("B") }
            VStack { Text("C"); Text("D") }
        }), [0])
    }

    func testExplicitSpacingKeepsItsGap() {
        XCTAssertEqual(gaps(VStack(spacing: 8) { Text("A"); Text("B") }), [8])
    }

    func testHStackIs8() {
        XCTAssertEqual(gaps(HStack { Text("A"); Text("B") }), [8])
    }

    /// The other #409 pairs.
    func testOtherMeasuredPairs() {
        XCTAssertEqual(gaps(VStack { Text("Title").font(.title); Text("Body") }), [0])
        XCTAssertEqual(gaps(VStack { Text("Label"); Button("Tap") {} }), [8])
        XCTAssertEqual(gaps(VStack { Color.red.frame(width: 40, height: 20); Color.blue.frame(width: 40, height: 20) }), [8])
        XCTAssertEqual(gaps(VStack { Text("Label"); Image(systemName: "star.fill") }), [0])
        XCTAssertEqual(gaps(HStack { Text("Label"); Color.blue.frame(width: 40, height: 20) }), [8])
    }

    /// A row's edge is text only when everything in it is; a Spacer at a
    /// column's edge is not text, and its own gaps are the Spacer's.
    func testRowsAndSpacers() {
        XCTAssertEqual(gaps(VStack { HStack { Text("A"); Text("B") }; Text("C") }), [0])
        XCTAssertEqual(gaps(VStack { HStack { Text("A"); Color.red }; Text("C") }), [8])
        XCTAssertEqual(gaps(VStack { VStack { Text("A"); Spacer() }; Text("C") }), [8])
        XCTAssertEqual(gaps(VStack { Text("A"); Spacer(); Text("C") }), [nil, nil])
    }

    // MARK: - View-tree adapter

    private func gaps<V: View>(_ stack: V) -> [Int?] {
        guard let stackView = stack as? any SpacingTestStack else {
            XCTFail("not a stack"); return []
        }
        return webStackGaps(mainAxis: stackView.mainAxis, spacing: stackView.declaredSpacing,
                            children: SpacingTestNode(stack).spacingChildren)
    }
}

private protocol SpacingTestStack {
    var mainAxis: SwiftOpenUI.Axis { get }
    var declaredSpacing: Int { get }
}
extension VStack: SpacingTestStack {
    var mainAxis: SwiftOpenUI.Axis { .vertical }
    var declaredSpacing: Int { spacing }
}
extension HStack: SpacingTestStack {
    var mainAxis: SwiftOpenUI.Axis { .horizontal }
    var declaredSpacing: Int { spacing }
}

/// The role each view's element gets from the Web renderers.
private struct SpacingTestNode: WebSpacingNode {
    let view: any View
    init(_ view: any View) { self.view = view }

    var spacingRole: WebSpacingRole {
        switch view {
        case is Text: return .text
        case let image as SwiftOpenUI.Image:
            if case .systemName = image.source { return .text }
            return .other
        case is Spacer: return .spacer
        case is any SpacingTestContentWrapper: return .content
        case let stack as any SpacingTestStack: return stack.mainAxis == .vertical ? .vStack : .hStack
        default: return .other
        }
    }

    var spacingChildren: [SpacingTestNode] {
        switch view {
        case let wrapper as any SpacingTestContentWrapper: return wrapper.wrapped.map(SpacingTestNode.init)
        case let stack as any SpacingTestStackContent: return stack.elements.map(SpacingTestNode.init)
        default: return []
        }
    }
}

private protocol SpacingTestContentWrapper { var wrapped: [any View] { get } }
extension FrameView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }
extension BackgroundView: SpacingTestContentWrapper { var wrapped: [any View] { [background, content] } }
extension BorderView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }
extension ForegroundColorView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }
extension FontModifiedView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }
extension BoldView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }
extension ItalicView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }
extension FontWeightView: SpacingTestContentWrapper { var wrapped: [any View] { [content] } }

private protocol SpacingTestStackContent { var elements: [any View] { get } }
extension VStack: SpacingTestStackContent {
    var elements: [any View] { webStackElements(of: content)?.map(\.view) ?? [content] }
}
extension HStack: SpacingTestStackContent {
    var elements: [any View] { webStackElements(of: content)?.map(\.view) ?? [content] }
}
