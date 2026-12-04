import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge
import Foundation

/// Stepper renders its label and a linked −/+ pair, with no value readout,
/// and makes the button that can't move the value insensitive
/// (RFC `docs/proposals/stepper-value-display.md`, option C).
final class GTK4StepperTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    private func children(_ widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
        var result: [UnsafeMutablePointer<GtkWidget>] = []
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            result.append(c)
            child = gtk_widget_get_next_sibling(c)
        }
        return result
    }

    /// The linked −/+ box and its two buttons.
    private func buttons(of row: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
        let pair = gtk_widget_has_css_class(row, "linked") != 0
            ? row : children(row).first { gtk_widget_has_css_class($0, "linked") != 0 }!
        return children(pair)
    }

    func testLabelAndLinkedPairWithoutReadout() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let binding = Binding<Double>(get: { 1 }, set: { _ in })
        let row = widgetFromOpaque(Stepper("Count", value: binding, in: 0...2).gtkCreateWidget())
        let parts = children(row)
        XCTAssertEqual(parts.count, 2, "label and the -/+ pair, nothing else")
        XCTAssertEqual(buttons(of: row).count, 2)
    }

    func testEmptyLabelIsJustThePair() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        let binding = Binding<Double>(get: { 1 }, set: { _ in })
        let row = widgetFromOpaque(Stepper(value: binding, in: 0...2).gtkCreateWidget())
        XCTAssertNotEqual(gtk_widget_has_css_class(row, "linked"), 0)
        XCTAssertEqual(children(row).count, 2)
    }

    func testRangeEndsMakeTheStuckButtonInsensitive() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        func sensitive(at v: Double) -> [Bool] {
            let binding = Binding<Double>(get: { v }, set: { _ in })
            let row = widgetFromOpaque(Stepper("S", value: binding, in: 0...2).gtkCreateWidget())
            return buttons(of: row).map { gtk_widget_get_sensitive($0) != 0 }
        }
        XCTAssertEqual(sensitive(at: 0), [false, true])
        XCTAssertEqual(sensitive(at: 1), [true, true])
        XCTAssertEqual(sensitive(at: 2), [true, false])
    }

    /// Emits "clicked" directly, as GTK4ButtonRefreshTests does.
    /// `gtk_widget_activate` doesn't work here: on a button that isn't in a
    /// realized window it never emits "clicked". Emitting directly also
    /// bypasses sensitivity, so the clamping is tested on its own.
    private func click(_ button: UnsafeMutablePointer<GtkWidget>) {
        let type = gtk_button_get_type()
        var value = GValue()
        g_value_init(&value, type)
        g_value_set_object(&value, gpointer(button))
        g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
        g_value_unset(&value)
    }

    func testClickClampsAndUpdatesSensitivity() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        var value = 1
        let binding = Binding<Int>(get: { value }, set: { value = $0 })
        let row = widgetFromOpaque(Stepper("S", value: binding, in: 0...2).gtkCreateWidget())
        let b = buttons(of: row)

        click(b[1])
        XCTAssertEqual(value, 2)
        XCTAssertEqual(b.map { gtk_widget_get_sensitive($0) != 0 }, [true, false])
        click(b[1])
        XCTAssertEqual(value, 2, "clamped at the upper bound")
        click(b[0]); click(b[0]); click(b[0])
        XCTAssertEqual(value, 0, "clamped at the lower bound")
        XCTAssertEqual(b.map { gtk_widget_get_sensitive($0) != 0 }, [false, true])
    }
}
