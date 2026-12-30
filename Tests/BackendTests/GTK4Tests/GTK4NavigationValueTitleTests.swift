import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A page pushed by value is titled with its destination's `.navigationTitle`,
/// found through custom views' bodies; a destination without one shows the
/// root page's title. The value is never the title (#155).
final class GTK4NavigationValueTitleTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private struct TitledDetail: View {
        let item: String
        var body: some View {
            VStack { Text("Detail: \(item)") }
                .navigationTitle(item)
                .padding()
        }
    }

    private struct UntitledDetail: View {
        let number: Int
        var body: some View { Text("Number \(number)") }
    }

    private struct Root: View {
        var body: some View {
            NavigationStack {
                Text("Root")
                    .navigationTitle("Navigation")
                    .navigationDestination(for: String.self) { TitledDetail(item: $0) }
                    .navigationDestination(for: Int.self) { UntitledDetail(number: $0) }
            }
        }
    }

    private var retained: [OpaquePointer] = []

    override func tearDown() {
        for widget in retained { g_object_unref(gpointer(widget)) }
        retained = []
        super.tearDown()
    }

    /// Render the stack and return its navigation context.
    private func renderContext() throws -> GTKNavigationContext {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
        let root = gtkRenderView(Root())
        g_object_ref_sink(gpointer(root))
        retained.append(root)
        guard let context = findContext(widgetFromOpaque(root)) else {
            XCTFail("No navigation context in the rendered stack")
            throw XCTSkip("no context")
        }
        return context
    }

    /// The stack's context goes with the stack: its destinations, which it
    /// keeps, don't keep it.
    func testContextIsFreedWithItsStack() throws {
        weak var context: GTKNavigationContext?
        try scoped {
            let live = try renderContext()
            live.pushValue(AnyHashable("Detail"))
            live.pushValue(AnyHashable(7))
            XCTAssertEqual(live.entries.count, 3)
            live.pop()
            context = live
        }
        XCTAssertNotNil(context)
        for widget in retained { g_object_unref(gpointer(widget)) }
        retained = []
        // Let the pop's pending page removal run.
        let end = Date().addingTimeInterval(1)
        while context != nil, Date() < end { _ = g_main_context_iteration(nil, 0) }
        XCTAssertNil(context, "the navigation context leaked")
    }

    private func scoped(_ body: () throws -> Void) rethrows { try body() }

    private func findContext(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKNavigationContext? {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if let data = g_object_get_data(object, "nav-context") {
            return Unmanaged<GTKNavigationContext>.fromOpaque(data).takeUnretainedValue()
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            if let found = findContext(c) { return found }
            child = gtk_widget_get_next_sibling(c)
        }
        return nil
    }

    private func headerTitle(_ context: GTKNavigationContext) -> String? {
        guard let widget = gtk_header_bar_get_title_widget(context.headerBar),
              let text = gtk_label_get_text(OpaquePointer(widget)) else { return nil }
        return String(cString: text)
    }

    func testRootTitle() throws {
        let context = try renderContext()
        XCTAssertEqual(context.entries.map(\.title), ["Navigation"])
    }

    func testTitleSetInsideCustomBodyIsFound() throws {
        let context = try renderContext()
        context.pushValue(AnyHashable("Alpha"))
        XCTAssertEqual(context.entries.last?.title, "Alpha")
        XCTAssertEqual(headerTitle(context), "Alpha")
    }

    func testUntitledDestinationShowsRootTitle() throws {
        let context = try renderContext()
        context.pushValue(AnyHashable(42))
        XCTAssertEqual(context.entries.count, 2)
        XCTAssertEqual(context.entries.last?.title, "Navigation")
        XCTAssertEqual(headerTitle(context), "Navigation")
        XCTAssertNotEqual(gtk_widget_get_visible(context.backButton), 0)
    }

    func testUntitledAfterTitledShowsRootTitle() throws {
        let context = try renderContext()
        context.pushValue(AnyHashable("Alpha"))
        context.pushValue(AnyHashable(42))
        XCTAssertEqual(context.entries.map(\.title), ["Navigation", "Alpha", "Navigation"])
        XCTAssertEqual(headerTitle(context), "Navigation")
    }

    func testUnregisteredValuePushesNothing() throws {
        let context = try renderContext()
        context.pushValue(AnyHashable(3.5))
        XCTAssertEqual(context.entries.count, 1)
    }
}
