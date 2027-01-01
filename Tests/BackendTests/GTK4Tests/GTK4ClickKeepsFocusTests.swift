import XCTest
import CGTK
import CGTKBridge
import SwiftOpenUI
@testable import BackendGTK4

/// A click on a button, toggle, stepper or segmented picker leaves the focus in
/// a text field, as in SwiftUI on macOS. GTK's own default moves it. A test
/// can't click with a pointer, so these look at the setting that decides it.
final class GTK4ClickKeepsFocusTests: XCTestCase {
    override func setUpWithError() throws {
        guard gtk_init_check() != 0 else { throw XCTSkip("GTK could not initialize in this environment.") }
    }

    func testControlsLeaveTheFocusWhereItIs() {
        check(Button("title") {}, "GtkButton", count: 1)
        check(Button(action: {}) { HStack { Text("a"); Text("view") } }, "GtkButton", count: 1)
        check(Button("plain") {}.buttonStyle(.plain), "GtkButton", count: 1)
        check(Toggle("check", isOn: .constant(false)), "GtkCheckButton", count: 1)
        check(Stepper("stepper", value: .constant(1), in: 0...2), "GtkButton", count: 2)
        check(Picker("", selection: 0, options: ["a", "b"], onChanged: { _ in }).pickerStyle(.segmented),
              "GtkToggleButton", count: 2)
    }

    /// `view` has `count` widgets of this type. None takes the focus on a
    /// click, and Tab reaches each.
    private func check<V: View>(_ view: V, _ type: String, count: Int, line: UInt = #line) {
        let root = widgetFromOpaque(gtkRenderView(view))
        g_object_ref_sink(gpointer(root))
        defer { g_object_unref(gpointer(root)) }
        let controls = all(in: root).filter { String(cString: g_type_name(gtk_swift_get_widget_type($0))) == type }
        XCTAssertEqual(controls.count, count, type, line: line)
        for control in controls {
            XCTAssertEqual(gtk_widget_get_focus_on_click(control), 0, type, line: line)
            XCTAssertNotEqual(gtk_widget_get_focusable(control), 0, type, line: line)
        }
    }

    private func all(in widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
        var result = [widget]
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            result += all(in: c)
            child = gtk_widget_get_next_sibling(c)
        }
        return result
    }
}
