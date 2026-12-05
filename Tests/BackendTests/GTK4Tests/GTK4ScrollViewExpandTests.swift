import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge
import Foundation

/// SwiftUI: a ScrollView is flexible only along the axes it scrolls on. On
/// the other axis it sizes like its content, expanding only if the content
/// does. Regression for `scrollview-vertical-hstack-sibling`: a vertical
/// ScrollView of a short Text next to a Color in an HStack split the row
/// 200/200 instead of hugging the text.
final class GTK4ScrollViewExpandTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private func render<V: View>(_ view: V) -> UnsafeMutablePointer<GtkWidget> {
        widgetFromOpaque(gtkRenderView(view))
    }

    func testVerticalScrollViewOfShortTextDoesNotExpandHorizontally() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let widget = render(ScrollView { Text("Row") })
        XCTAssertEqual(
            gtk_widget_get_hexpand(widget), 0,
            "vertical ScrollView must hug non-expanding content horizontally"
        )
        XCTAssertNotEqual(
            gtk_widget_get_vexpand(widget), 0,
            "vertical ScrollView must expand along its scroll axis"
        )
    }

    func testHorizontalScrollViewOfShortTextDoesNotExpandVertically() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let widget = render(ScrollView(.horizontal) { Text("Row") })
        XCTAssertNotEqual(gtk_widget_get_hexpand(widget), 0)
        XCTAssertEqual(
            gtk_widget_get_vexpand(widget), 0,
            "horizontal ScrollView must hug non-expanding content vertically"
        )
    }

    func testBothAxesScrollViewExpandsBothWays() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let widget = render(ScrollView([.horizontal, .vertical]) { Text("Row") })
        XCTAssertNotEqual(gtk_widget_get_hexpand(widget), 0)
        XCTAssertNotEqual(gtk_widget_get_vexpand(widget), 0)
    }

    func testVerticalScrollViewOfWideContentExpandsHorizontally() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let widget = render(ScrollView { Text("Row").frame(maxWidth: .infinity) })
        XCTAssertNotEqual(
            gtk_widget_get_hexpand(widget), 0,
            "vertical ScrollView must expand horizontally when its content does"
        )
        XCTAssertNotEqual(gtk_widget_get_vexpand(widget), 0)
    }
}
