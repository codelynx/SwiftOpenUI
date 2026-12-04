import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// NavigationLink(value:) and pushed-page titles. SwiftUI reference
/// (macOS 27.2.1, ParityNavigation's destinations): "Go to Alpha" shows
/// "Detail: Alpha" titled "Alpha"; "Push 42" shows "Number: 42" titled
/// "Number 42"; a destination without .navigationTitle shows the root's
/// "Navigation", also when pushed above "Alpha".
final class WebNavigationTests: XCTestCase {

    func testValueLinkPushesItsValue() {
        let link = NavigationLink("Go to Alpha", value: "Alpha")
        XCTAssertEqual(webNavigationLinkAction(pushValue: link.pushValue),
                       .pushValue(AnyHashable("Alpha")))
    }

    func testDestinationLinkPushesItsDestination() {
        let link = NavigationLink("Details") { Text("Details") }
        XCTAssertEqual(webNavigationLinkAction(pushValue: link.pushValue), .pushDestination)
    }

    func testPushedPageTakesTheDestinationTitle() {
        XCTAssertEqual(webPushedPageTitle(destinationTitle: "Alpha", rootTitle: "Navigation"), "Alpha")
    }

    func testPushedPageWithoutTitleShowsTheRootTitle() {
        XCTAssertEqual(webPushedPageTitle(destinationTitle: nil, rootTitle: "Navigation"), "Navigation")
    }

    func testRootTitle() {
        XCTAssertEqual(webRootPageTitle("Navigation"), "Navigation")
        XCTAssertEqual(webRootPageTitle(nil), "Home")
    }

    func testCaptureKeepsTheOutermostTitle() {
        var capture = WebNavigationTitleCapture()
        capture.begin()
        capture.record("Outer")
        capture.record("Inner")
        XCTAssertEqual(capture.end(), "Outer")
    }

    func testCaptureWithoutTitle() {
        var capture = WebNavigationTitleCapture()
        capture.begin()
        XCTAssertNil(capture.end())
    }

    /// A title rendered outside a capture (a closure-based link's
    /// destination) doesn't leak into the next page.
    func testTitleOutsideCaptureIsIgnored() {
        var capture = WebNavigationTitleCapture()
        capture.record("Stray")
        capture.begin()
        XCTAssertNil(capture.end())
    }

    /// A page pushed while another renders (an initial path) has its own
    /// title, and the outer page keeps its own.
    func testNestedCaptures() {
        var capture = WebNavigationTitleCapture()
        capture.begin()
        capture.record("Root")
        capture.begin()
        capture.record("Pushed")
        XCTAssertEqual(capture.end(), "Pushed")
        XCTAssertEqual(capture.end(), "Root")
    }
}
