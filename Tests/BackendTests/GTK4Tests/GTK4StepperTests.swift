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

    func testClickClampsAndUpdatesSensitivity() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0, "GTK not available (headless)")
        var value = 1
        let binding = Binding<Int>(get: { value }, set: { value = $0 })
        let row = widgetFromOpaque(Stepper("S", value: binding, in: 0...2).gtkCreateWidget())
        let b = buttons(of: row)

        _ = gtk_widget_activate(b[1])
        XCTAssertEqual(value, 2)
        XCTAssertEqual(b.map { gtk_widget_get_sensitive($0) != 0 }, [true, false])
        _ = gtk_widget_activate(b[0]); _ = gtk_widget_activate(b[0])
        XCTAssertEqual(value, 0)
        XCTAssertEqual(b.map { gtk_widget_get_sensitive($0) != 0 }, [false, true])
    }
}
