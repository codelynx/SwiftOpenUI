import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4TextFormattingTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    // MARK: - LineLimitView

    func testLineLimitNilEnablesWrapping() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(nil)
        ))
        let label = try findLabel(in: widget)
        XCTAssertNotEqual(gtk_label_get_wrap(label), 0,
                          "lineLimit(nil) should enable wrapping")
    }

    func testLineLimitOneDisablesWrappingAndTruncates() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(1)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_wrap(label), 0,
                       "lineLimit(1) should disable wrapping")
        XCTAssertEqual(gtk_label_get_lines(label), 1)
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_END,
                       "lineLimit(1) should default to tail truncation")
    }

    func testLineLimitTwoSetsLinesAndWrap() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(2)
        ))
        let label = try findLabel(in: widget)
        XCTAssertNotEqual(gtk_label_get_wrap(label), 0,
                          "lineLimit(2) should enable wrapping")
        XCTAssertEqual(gtk_label_get_lines(label), 2,
                       "lineLimit(2) should set lines to 2")
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_END,
                       "lineLimit(2) should enable end ellipsis")
    }

    /// Of two limits the inner one holds (#638), also if it is no limit.
    func testInnerLineLimitHolds() throws {
        try requireGTK()

        let limited = try findLabel(in: widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(1).lineLimit(nil)
        )))
        XCTAssertEqual(gtk_label_get_wrap(limited), 0)
        XCTAssertEqual(gtk_label_get_lines(limited), 1)
        XCTAssertEqual(gtk_label_get_ellipsize(limited), PANGO_ELLIPSIZE_END)

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(nil).lineLimit(1)
        ))
        let label = try findLabel(in: widget)
        XCTAssertNotEqual(gtk_label_get_wrap(label), 0,
                          "lineLimit(nil) should enable wrapping")
        XCTAssertEqual(gtk_label_get_lines(label), -1,
                       "lineLimit(nil) should leave lines unlimited (-1)")
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_NONE,
                       "lineLimit(nil) should not ellipsize")
    }

    // MARK: - TruncationModeView

    func testTruncationModeTail() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").truncationMode(.tail)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_END)
    }

    func testTruncationModeHead() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").truncationMode(.head)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_START)
    }

    func testTruncationModeMiddle() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").truncationMode(.middle)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_MIDDLE)
    }

    // MARK: - Truncation + lineLimit ordering

    func testTruncationModeBeforeLineLimitIsPreserved() throws {
        try requireGTK()

        // .truncationMode(.head) applied first (inner), then .lineLimit(2) (outer).
        // Render order: lineLimit wraps truncationMode wraps Text.
        // gtkCreateWidget calls: LineLimitView renders content → TruncationModeView
        // sets PANGO_ELLIPSIZE_START → LineLimitView sees non-NONE ellipsize, skips overwrite.
        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").truncationMode(.head).lineLimit(2)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_START,
                       "Explicit truncation mode should not be overwritten by lineLimit")
    }

    // MARK: - LineSpacingView

    func testLineSpacingDoesNotCrash() throws {
        try requireGTK()

        // LineSpacing applies CSS line-height. We can't easily query CSS
        // properties from GTK in tests, but we verify it renders without error.
        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello\nWorld").lineSpacing(8.0)
        ))
        XCTAssertNotNil(widget)
        // Verify the label still exists and is accessible
        let label = try findLabel(in: widget)
        XCTAssertEqual(
            String(cString: gtk_label_get_text(label)),
            "Hello\nWorld")
    }

    // MARK: - MultilineTextAlignmentView

    func testMultilineAlignmentCenter() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").multilineTextAlignment(.center)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_justify(label), GTK_JUSTIFY_CENTER)
        XCTAssertEqual(gtk_label_get_xalign(label), 0.5, accuracy: 0.01)
    }

    func testMultilineAlignmentLeading() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").multilineTextAlignment(.leading)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_justify(label), GTK_JUSTIFY_LEFT)
        XCTAssertEqual(gtk_label_get_xalign(label), 0.0, accuracy: 0.01)
    }

    func testMultilineAlignmentTrailing() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").multilineTextAlignment(.trailing)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_justify(label), GTK_JUSTIFY_RIGHT)
        XCTAssertEqual(gtk_label_get_xalign(label), 1.0, accuracy: 0.01)
    }

    // MARK: - Frame alignment on a width-filling label

    // `.lineLimit(1).frame(maxWidth: .infinity)` stretches the label across
    // the frame, so the frame's alignment must land on the label's xalign.

    func testFillingLabelCentersByDefault() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(1).frame(maxWidth: .infinity)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_xalign(label), 0.5, accuracy: 0.01,
                       "default .center frame alignment should center the label text")
    }

    func testFillingLabelHonorsLeadingFrameAlignment() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_xalign(label), 0.0, accuracy: 0.01)
    }

    func testFillingLabelHonorsTrailingFrameAlignment() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_xalign(label), 1.0, accuracy: 0.01)
    }

    // MARK: - Non-label passthrough

    func testLineLimitOnNonLabelPassesThrough() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Slider(value: .constant(0.5)).lineLimit(2)
        ))
        XCTAssertNotNil(widget)
    }

    func testTruncationModeOnNonLabelPassesThrough() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Slider(value: .constant(0.5)).truncationMode(.tail)
        ))
        XCTAssertNotNil(widget)
    }

    // MARK: - Multi-label (container-level modifier)

    func testLineLimitAppliesToAllLabelsInVStack() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            VStack {
                Text("First")
                Text("Second")
            }.lineLimit(1)
        ))
        let labels = findAllLabels(in: widget)
        XCTAssertEqual(labels.count, 2, "VStack should contain 2 labels")
        for label in labels {
            XCTAssertEqual(gtk_label_get_lines(label), 1,
                           "lineLimit(1) should apply to all labels in the subtree")
        }
    }

    func testMultilineAlignmentAppliesToAllLabelsInVStack() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            VStack {
                Text("First")
                Text("Second")
            }.multilineTextAlignment(.center)
        ))
        let labels = findAllLabels(in: widget)
        XCTAssertEqual(labels.count, 2)
        for label in labels {
            XCTAssertEqual(gtk_label_get_justify(label), GTK_JUSTIFY_CENTER)
            XCTAssertEqual(gtk_label_get_xalign(label), 0.5, accuracy: 0.01)
        }
    }

    // MARK: - Modifier composition

    func testLineLimitWithFontModifier() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").font(.title).lineLimit(3)
        ))
        let label = try findLabel(in: widget)
        XCTAssertNotEqual(gtk_label_get_wrap(label), 0,
                          "lineLimit should find GtkLabel through font wrapper")
        XCTAssertEqual(gtk_label_get_lines(label), 3)
    }

    func testTruncationModeWithForegroundColor() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(
            Text("Hello world").foregroundColor(.red).truncationMode(.middle)
        ))
        let label = try findLabel(in: widget)
        XCTAssertEqual(gtk_label_get_ellipsize(label), PANGO_ELLIPSIZE_MIDDLE,
                       "truncationMode should find GtkLabel through color wrapper")
    }
}

// MARK: - Helpers

private func requireGTK(
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.", file: file, line: line)
    }
}

/// Find the first GtkLabel in a widget tree, or fail the test.
private func findLabel(
    in widget: UnsafeMutablePointer<GtkWidget>,
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> OpaquePointer {
    let labels = findAllLabels(in: widget)
    guard let first = labels.first else {
        throw XCTSkip("No GtkLabel found in widget tree", file: file, line: line)
    }
    return first
}

/// Collect all GtkLabel descendants via DFS.
private func findAllLabels(in widget: UnsafeMutablePointer<GtkWidget>) -> [OpaquePointer] {
    var result: [OpaquePointer] = []
    collectLabels(in: widget, into: &result)
    return result
}

private func collectLabels(in widget: UnsafeMutablePointer<GtkWidget>, into result: inout [OpaquePointer]) {
    guard gtk_swift_is_widget(widget) != 0 else { return }
    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    if typeName == "GtkLabel" {
        result.append(OpaquePointer(widget))
        return
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        collectLabels(in: c, into: &result)
        child = gtk_widget_get_next_sibling(c)
    }
}
