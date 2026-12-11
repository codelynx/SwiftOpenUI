#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// In SwiftUI every text style is regular weight except `.headline`, which
/// is semibold. GTK4 drew `.title2`, `.subheadline` (every parity section
/// header) and `.caption2` bold too. Win32's fix and model: #408,
/// Win32FontWeightTests.
final class GTK4FontWeightTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
    }

    private static let presets: [(String, Font)] = [
        ("largeTitle", .largeTitle), ("title", .title), ("title2", .title2),
        ("title3", .title3), ("headline", .headline), ("subheadline", .subheadline),
        ("body", .body), ("callout", .callout), ("footnote", .footnote),
        ("caption", .caption), ("caption2", .caption2),
    ]

    func testOnlyHeadlineSetsAWeight() {
        for (name, font) in Self.presets {
            XCTAssertEqual(gtkFontCSS(font).contains("font-weight: bold"), name == "headline",
                           "\(name): \(gtkFontCSS(font))")
        }
    }

    /// The label as drawn: its Pango weight.
    func testOnlyHeadlineRendersBold() throws {
        for (name, font) in Self.presets {
            let label = try render(Text("Weight").font(font))
            defer { g_object_unref(gpointer(label)) }
            let weight = try labelWeight(label)
            if name == "headline" {
                XCTAssertGreaterThanOrEqual(weight, Int(PANGO_WEIGHT_SEMIBOLD.rawValue), name)
            } else {
                XCTAssertEqual(weight, Int(PANGO_WEIGHT_NORMAL.rawValue), name)
            }
        }
    }

    /// The sizes are unchanged.
    func testSizesAreUnchanged() {
        let sizes: [(Font, Int)] = [
            (.largeTitle, 28), (.title, 24), (.title2, 20), (.title3, 18), (.subheadline, 12),
            (.body, 14), (.callout, 12), (.footnote, 10), (.caption, 12), (.caption2, 10),
        ]
        for (font, size) in sizes {
            XCTAssertTrue(gtkFontCSS(font).contains("font-size: \(size)px;"), gtkFontCSS(font))
        }
        XCTAssertFalse(gtkFontCSS(.headline).contains("font-size"))
    }

    /// `.bold()` and `.fontWeight(_:)` still set their own weight.
    func testBoldAndFontWeightStillApply() throws {
        let bold = try render(Text("Weight").font(.subheadline).bold())
        defer { g_object_unref(gpointer(bold)) }
        XCTAssertGreaterThanOrEqual(try labelWeight(bold), Int(PANGO_WEIGHT_BOLD.rawValue))
        let semibold = try render(Text("Weight").font(.caption2).fontWeight(.semibold))
        defer { g_object_unref(gpointer(semibold)) }
        XCTAssertEqual(try labelWeight(semibold), Int(PANGO_WEIGHT_SEMIBOLD.rawValue))
    }

    /// A font changed by state rebuilds through the same mapping, so the
    /// weight follows: regular, bold for `.headline`, regular again.
    func testFontChangedByStateGetsTheSameWeight() throws {
        fontBinding = nil
        let root = try render(FontSwitcher())
        defer { g_object_unref(gpointer(root)) }
        XCTAssertEqual(try labelWeight(try label(in: root)), Int(PANGO_WEIGHT_NORMAL.rawValue))
        for (font, bold) in [(Font.headline, true), (.subheadline, false), (.title2, false),
                             (.headline, true), (.caption2, false)] {
            fontBinding?.wrappedValue = font
            for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
            let weight = try labelWeight(try label(in: root))
            if bold {
                XCTAssertGreaterThanOrEqual(weight, Int(PANGO_WEIGHT_SEMIBOLD.rawValue), "\(font)")
            } else {
                XCTAssertEqual(weight, Int(PANGO_WEIGHT_NORMAL.rawValue), "\(font)")
            }
        }
    }
}

// MARK: - Fixtures and helpers

private nonisolated(unsafe) var fontBinding: Binding<Font>?

private struct FontSwitcher: View {
    @SwiftOpenUI.State var font: Font = .subheadline
    var body: some View {
        if fontBinding == nil { fontBinding = $font }
        return Text("Weight").font(font)
    }
}

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

private func label(in root: Widget) throws -> Widget {
    if gtk_swift_is_label(root) != 0 { return root }
    var child = gtk_widget_get_first_child(root)
    while let c = child {
        if let found = try? label(in: c) { return found }
        child = gtk_widget_get_next_sibling(c)
    }
    throw XCTSkip("no label")
}

/// The weight Pango draws the label with, from its CSS.
private func labelWeight(_ widget: Widget) throws -> Int {
    let label = try label(in: widget)
    let context = gtk_widget_get_pango_context(label)
    let description = pango_context_get_font_description(context)
    return Int(pango_font_description_get_weight(description).rawValue)
}
#endif
