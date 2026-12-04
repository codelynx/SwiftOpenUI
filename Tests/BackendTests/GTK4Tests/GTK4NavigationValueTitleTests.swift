import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A page pushed by value is titled with its destination's `.navigationTitle`,
/// or has no title; never with the value itself (#155).
final class GTK4NavigationValueTitleTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private func makeContext() throws -> GTKNavigationContext {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
        let headerBar = gtk_header_bar_new()!
        let backButton = gtk_button_new_with_label("Back")!
        gtk_header_bar_pack_start(OpaquePointer(headerBar), backButton)
        let stack = gtk_stack_new()!
        g_object_ref_sink(gpointer(headerBar))
        g_object_ref_sink(gpointer(stack))
        let context = GTKNavigationContext(
            stack: OpaquePointer(stack), headerBar: OpaquePointer(headerBar), backButton: backButton)
        context.push(title: "Root") { OpaquePointer(gtk_label_new("root")!) }
        return context
    }

    private func register(_ context: GTKNavigationContext, title: String) {
        context.destinationRegistry.register(for: Int.self) { value in
            GTKResolvedDestination(
                widget: OpaquePointer(gtk_label_new("Detail \(value)")!),
                title: title, toolbarItems: [])
        }
    }

    private func headerTitle(_ context: GTKNavigationContext) -> String? {
        guard let widget = gtk_header_bar_get_title_widget(context.headerBar),
              let text = gtk_label_get_text(OpaquePointer(widget)) else { return nil }
        return String(cString: text)
    }

    func testDestinationTitleIsUsed() throws {
        let context = try makeContext()
        register(context, title: "Number")
        context.pushValue(AnyHashable(42))
        XCTAssertEqual(context.entries.count, 2)
        XCTAssertEqual(context.entries.last?.title, "Number")
        XCTAssertEqual(headerTitle(context), "Number")
    }

    func testNoDestinationTitleMeansNoTitle() throws {
        let context = try makeContext()
        register(context, title: "")
        context.pushValue(AnyHashable(42))
        XCTAssertEqual(context.entries.count, 2)
        XCTAssertEqual(context.entries.last?.title, "")
        XCTAssertEqual(headerTitle(context), "")
        XCTAssertNotEqual(gtk_widget_get_visible(context.backButton), 0)
    }

    func testUnregisteredValuePushesNothing() throws {
        let context = try makeContext()
        context.pushValue(AnyHashable("unregistered"))
        XCTAssertEqual(context.entries.count, 1)
    }
}
