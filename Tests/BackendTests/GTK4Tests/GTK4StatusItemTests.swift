import XCTest
import CGTK
import SwiftOpenUI
@testable import BackendGTK4

final class GTK4StatusItemTests: XCTestCase {
    private func printed(_ value: OpaquePointer) -> String {
        g_variant_ref_sink(value)
        defer { g_variant_unref(value) }
        let text = g_variant_print(value, 0)!
        defer { g_free(text) }
        return String(cString: text)
    }

    func testLayout() {
        let nodes = gtkStatusMenuNodes([
            .item(title: "Open_it", isDisabled: false, action: {}),
            .divider,
            .submenu(title: "More", isDisabled: false, entries: [
                .item(title: "About", isDisabled: true, action: {})
            ]),
        ])
        XCTAssertEqual(
            printed(gtkStatusLayout(nodes, at: 0)),
            "(0, {'children-display': <'submenu'>}, ["
                + "<(1, {'label': <'Open__it'>}, @av [])>, "
                + "<(2, {'type': <'separator'>}, @av [])>, "
                + "<(3, {'label': <'More'>, 'children-display': <'submenu'>}, ["
                + "<(4, {'label': <'About'>, 'enabled': <false>}, @av [])>])>])"
        )
    }
}
