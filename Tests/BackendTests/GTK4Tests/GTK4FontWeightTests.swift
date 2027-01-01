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
            XCTAssertEqual(gtkFontCSS(font).weight, name == "headline" ? "font-weight: 700;" : nil,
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

    /// A font made with a weight is drawn in it (#685).
    func testAFontWithAWeight() throws {
        let weights: [(FontWeight, Int)] = [
            (.ultraLight, 100), (.thin, 200), (.light, 300), (.regular, 400), (.medium, 500),
            (.semibold, 600), (.bold, 700), (.heavy, 800), (.black, 900),
        ]
        for (weight, expected) in weights {
            for font in [Font.system(size: 20, weight: weight), .subheadline.weight(weight), .headline.weight(weight)] {
                let label = try render(Text("Weight").font(font))
                defer { g_object_unref(gpointer(label)) }
                XCTAssertEqual(try labelWeight(label), expected, "\(font)")
            }
        }
        XCTAssertEqual(gtkFontCSS(.system(size: 20, weight: .bold)).size, "font-size: 20px;")
        XCTAssertNil(gtkFontCSS(.system(size: 20)).weight)
    }

    /// What replaces the weight of a font, and what doesn't.
    func testAWeightAroundOrInAFont() throws {
        let text = Text("Weight"), bold = Font.system(size: 20, weight: .bold), light = Font.system(size: 20, weight: .light)
        let views: [(String, AnyView, Int)] = [
            ("light around", AnyView(text.font(bold).fontWeight(.light)), 300),
            ("light inside", AnyView(text.fontWeight(.light).font(bold)), 300),
            ("bold() around", AnyView(text.font(light).bold()), 700),
            ("bold() inside", AnyView(text.bold().font(light)), 700),
            ("regular around", AnyView(text.font(bold).fontWeight(.regular)), 400),
            ("regular inside", AnyView(text.fontWeight(.regular).font(bold)), 400),
            ("light around, stack", AnyView(VStack { text.font(bold) }.fontWeight(.light)), 300),
            ("light inside, stack", AnyView(VStack { text.fontWeight(.light) }.font(bold)), 300),
            ("the font around a stack", AnyView(VStack { text }.font(bold)), 700),
            ("light in bold", AnyView(text.font(light).font(bold)), 300),
            ("light in bold, stack", AnyView(VStack { text.font(light) }.font(bold)), 300),
            ("regular in bold, stack", AnyView(VStack { text.font(.system(size: 20)) }.font(bold)), 400),
            ("regular in headline", AnyView(text.font(.system(size: 20)).font(.headline)), 400),
            ("regular in headline, stack", AnyView(VStack { text.font(.system(size: 20)) }.font(.headline)), 400),
            ("light in headline, stack", AnyView(VStack { text.font(light) }.font(.headline)), 300),
            ("title in bold, stack", AnyView(VStack { text.font(.title) }.font(bold)), 400),
            ("headline in light, stack", AnyView(VStack { text.font(.headline) }.font(light)), 700),
            ("bold in title, stack", AnyView(VStack { text.font(bold) }.font(.title)), 700),
            ("light in bold in title", AnyView(VStack { VStack { text.font(light) }.font(bold) }.font(.title)), 300),
            ("title in bold in light weight", AnyView(VStack { VStack { text.font(.title) }.font(bold) }.fontWeight(.light)), 300),
            ("title in light weight in bold", AnyView(VStack { VStack { text.font(.title) }.fontWeight(.light) }.font(bold)), 300),
            ("a button's title", AnyView(Button("Weight") {}.font(bold)), 700),
        ]
        for (name, view, expected) in views {
            let widget = try render(view)
            defer { g_object_unref(gpointer(widget)) }
            XCTAssertEqual(try labelWeight(widget), expected, name)
        }
    }

    /// Only the weight of the font changes.
    func testAWeightChangedByState() throws {
        fontBinding = nil
        let root = try render(FontSwitcher())
        defer { g_object_unref(gpointer(root)) }
        for (weight, expected) in [(FontWeight.bold, 700), (.light, 300), (.regular, 400), (.bold, 700)] {
            fontBinding?.wrappedValue = .system(size: 20, weight: weight)
            for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
            XCTAssertEqual(try labelWeight(try label(in: root)), expected)
        }
    }

    /// The sizes are unchanged.
    func testSizesAreUnchanged() {
        let sizes: [(Font, Int)] = [
            (.largeTitle, 28), (.title, 24), (.title2, 20), (.title3, 18), (.subheadline, 12),
            (.body, 14), (.callout, 12), (.footnote, 10), (.caption, 12), (.caption2, 10),
        ]
        for (font, size) in sizes {
            XCTAssertEqual(gtkFontCSS(font).size, "font-size: \(size)px;")
        }
        XCTAssertNil(gtkFontCSS(.headline).size)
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

private struct NoLabel: Error {}

private func label(in root: Widget) throws -> Widget {
    if gtk_swift_is_label(root) != 0 { return root }
    var child = gtk_widget_get_first_child(root)
    while let c = child {
        if let found = try? label(in: c) { return found }
        child = gtk_widget_get_next_sibling(c)
    }
    throw NoLabel()
}

/// The weight Pango draws the label with, from its CSS.
private func labelWeight(_ widget: Widget) throws -> Int {
    let label = try label(in: widget)
    let context = gtk_widget_get_pango_context(label)
    let description = pango_context_get_font_description(context)
    return Int(pango_font_description_get_weight(description).rawValue)
}
#endif
