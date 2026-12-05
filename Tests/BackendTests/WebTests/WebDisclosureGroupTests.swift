import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// DisclosureGroup's <summary> on Web: the label view when there is one
/// (DisclosureGroup(content:label:), and every OutlineGroup parent row),
/// else the title string.
final class WebDisclosureGroupTests: XCTestCase {

    func testTitleFormShowsTheTitle() {
        let group = DisclosureGroup("String title") { Text("content") }
        XCTAssertEqual(webDisclosureSummary(title: group.title, hasLabelView: group.labelView != nil),
                       .title("String title"))
    }

    /// The label-view form has an empty title; the summary must show the
    /// label view, not that empty title.
    func testLabelFormShowsTheLabelView() {
        let group = DisclosureGroup { Text("content") } label: { Text("a") }
        XCTAssertEqual(group.title, "")
        XCTAssertEqual(webDisclosureSummary(title: group.title, hasLabelView: group.labelView != nil),
                       .labelView)
    }
}
