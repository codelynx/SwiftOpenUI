import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A view in an `if` is an Optional, and `as?` sees the view through it:
/// checks for what a view is must not take the `if` for that view.
final class GTK4ViewInIfTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    /// A control that reads an @Observable model while it is described goes
    /// on following it after an update in place, in an `if` or not.
    func testControlInAnIfFollowsAnObservableModel() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
        for wrapped in [false, true] {
            model = Model()
            let window = gtk_window_new()!
            gtk_window_set_child(windowPointer(window), widgetFromOpaque(
                wrapped ? gtkRenderView(InIf()) : gtkRenderView(Plain())))
            gtk_window_present(windowPointer(window))
            spin()
            for value in [10.0, 20, 30, 40] {
                model.value = value
                spin()
                let scale = try XCTUnwrap(find("GtkScale", in: window))
                let shown = gtk_range_get_value(UnsafeMutableRawPointer(scale).assumingMemoryBound(to: GtkRange.self))
                XCTAssertEqual(shown, value, "in an if: \(wrapped)")
            }
            gtk_window_destroy(windowPointer(window))
            spin()
        }
    }

    /// A List's rows have the same paths whether it is short or long, so
    /// they keep their state when it grows past the lazy threshold.
    func testListRowsInAnIfKeepTheirPaths() {
        func check<V: View>(_ view: V, line: UInt = #line) {
            XCTAssertEqual(gtkListRowBuilders(view).map(\.path), layoutElements(of: view)?.map(\.path), line: line)
        }
        let shown = true
        check(Group { ForEach(0..<3) { Text("\($0)") } })
        check(Group { if shown { ForEach(0..<3) { Text("\($0)") } } })
        check(Group { if shown { ForEach(0..<3) { Text("\($0)") }.bold() } })
        check(Group { if shown { ForEach(0..<3) { Text("\($0)") }.padding(2) } })
        check(Group { if shown { ForEach(0..<3) { Text("\($0)") } } else { Text("none") } })
        check(ForEach(0..<2) { _ in if shown { ForEach(0..<3) { Text("\($0)") } } })
        check(content { if shown { ForEach(0..<3) { Text("\($0)") } } })
        check(content { if shown { Text("a").bold() } })
        check(content { if !shown { Text("a") } else { ForEach(0..<3) { Text("\($0)"); Text("x") } } })
    }

    /// Nor does an `if` make a long List build its rows' views up front.
    func testListRowsInAnIfStayLazy() {
        for shown in [true, false] {
            var built = 0
            let rows = gtkListRowBuilders(content {
                if shown {
                    ForEach(0..<1000) { i -> Text in built += 1; return Text("\(i)") }
                } else {
                    ForEach(0..<500) { i -> Text in built += 1; return Text("\(i)") }
                }
            })
            XCTAssertEqual(rows.count, shown ? 1000 : 500)
            XCTAssertLessThanOrEqual(built, 1)
        }
        XCTAssertEqual(gtkListRowBuilders(content { if gtk_is_initialized() == 99 { Text("a") } }).count, 0)
    }

    private func content<V: View>(@ViewBuilder _ make: () -> V) -> V { make() }

    private func spin() {
        let end = Date().addingTimeInterval(0.1)
        while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }
    }

    private func find(_ type: String, in widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
        if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == type { return widget }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            if let found = find(type, in: c) { return found }
            child = gtk_widget_get_next_sibling(c)
        }
        return nil
    }
}

@Observable private final class Model { var value = 0.0 }
nonisolated(unsafe) private var model = Model()

private struct InIf: View {
    @SwiftOpenUI.State private var shown = true
    var body: some View {
        if shown { Slider(value: Binding(get: { model.value }, set: { model.value = $0 }), in: 0...100) }
    }
}

private struct Plain: View {
    @SwiftOpenUI.State private var shown = true
    var body: some View {
        Slider(value: Binding(get: { model.value }, set: { model.value = $0 }), in: 0...100)
    }
}
