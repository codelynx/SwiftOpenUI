import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

// #248: a row whose children don't fit shrinks them, as SwiftUI's HStack
// does. The width is only known in Compose, so Compose shares it out
// (ComposeRenderHost's RenderSwiftRow, distributeRowWidths in RowWidths.kt,
// tested by RowWidthsTest on the JVM). Swift's part: each child's ideal
// size, and its `.layoutPriority` and `.fixedSize` as node props.

final class AndroidRowOverflowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
    }

    /// `.layoutPriority` marks the content's node and keeps its type, so the
    /// row stays a Swift-laid row. (On develop this crashed: no renderer.)
    func testLayoutPriorityMarksTheNode() {
        let node = androidRenderView(HStack(spacing: 8) {
            Text("Priority text").layoutPriority(1)
            Text("Other text")
        })
        XCTAssertEqual(node.children.map(\.type), ["text", "text"])
        XCTAssertEqual(node.children.map { $0.props["layoutPriority"] }, ["1.0", nil])
        XCTAssertNotNil(node.layout, "text with a priority keeps the Swift-side layout")
    }

    /// `.fixedSize` marks the content's node with its fixed axes.
    func testFixedSizeMarksTheNode() {
        let node = androidRenderView(HStack {
            Text("both").fixedSize()
            Text("width").fixedSize(horizontal: true, vertical: false)
            Text("height").fixedSize(horizontal: false, vertical: true)
            Text("plain")
        })
        XCTAssertEqual(node.children.map { $0.props["fixedSize"] }, ["hv", "h", "v", nil])
        XCTAssertNotNil(node.layout)
    }

    /// A button keeps its action through the modifier.
    func testModifiedButtonKeepsItsAction() {
        var tapped = false
        let node = androidRenderView(HStack {
            Button("Go") { tapped = true }.layoutPriority(1)
        })
        let button = node.children[0]
        XCTAssertEqual(button.type, "button")
        androidButtonActions[button.id]?()
        XCTAssertTrue(tapped)
    }

    /// Swift gives each child its ideal size and position; a row that fits
    /// is drawn exactly so. An overflowing row gets the same ideal layout,
    /// and Compose shrinks it.
    func testSwiftGivesIdealSizes() {
        let node = androidRenderView(HStack(spacing: 8) {
            Button("Focus Name") {}
            Button("Focus Email") {}
            Button("Clear Focus") {}
            Button("Reset All") {}
        })
        let layouts = node.children.map { $0.layout ?? [:] }
        XCTAssertEqual(layouts.map { $0["width"] }, [138, 147, 147, 129])
        XCTAssertEqual(layouts.map { $0["x"] }, [0, 146, 301, 456])
        XCTAssertEqual(node.layout?["width"], 585, "wider than a phone: Compose shrinks it")
    }
}
