import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4ControlSizeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    func testSmallButtonsAndSegmentedPickersAreSmaller() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        let button = Button("Disconnect") {}
        let picker = Picker("Section", selection: .constant(0)) {
            Text("Audio").tag(0)
            Text("Gestures").tag(1)
        }.pickerStyle(.segmented).labelsHidden()

        XCTAssertLessThan(naturalWidth(button.controlSize(.small)), naturalWidth(button))
        XCTAssertLessThan(naturalWidth(picker.controlSize(.small)), naturalWidth(picker))
    }

    func testSmallNavigationLinksAreSmaller() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize.")

        let link = NavigationLink("Details") { Text("page") }

        XCTAssertLessThan(naturalWidth(link.controlSize(.small)), naturalWidth(link))
    }

    private func naturalWidth(_ view: some View) -> Int32 {
        let widget = widgetFromOpaque(gtkRenderView(view))
        let window = gtk_window_new()!
        defer { gtk_window_destroy(windowPointer(window)) }
        gtk_window_set_child(windowPointer(window), widget)
        var natural: gint = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
        return natural
    }
}
