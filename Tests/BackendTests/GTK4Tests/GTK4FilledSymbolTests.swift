#if os(Linux)
import XCTest
import SwiftOpenUI
import SwiftOpenUISymbols
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// SF `.fill` names draw in the filled Material Symbols family
/// (M-Symbols-3b, #419); their outlined counterparts, `Image(material:)`
/// and the missing-symbol placeholder stay outlined. Win32's tests:
/// Win32IconFontTests.
final class GTK4FilledSymbolTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
        gtkRegisterBundledIconFonts()
    }

    private let filled = MaterialSymbolsResources.roundedFilledFamilyName
    private let outlined = MaterialSymbolsResources.roundedRegularFamilyName

    // MARK: Markup

    func testFillNamesUseTheFilledFamily() throws {
        for (name, isFilled) in [("star.fill", true), ("star", false),
                                 ("heart.fill", true), ("heart", false)] {
            let markup = try symbolMarkup(Image(systemName: name))
            XCTAssertEqual(family(in: markup), isFilled ? filled : outlined, "\(name): \(markup)")
        }
    }

    func testMaterialNamesAndThePlaceholderStayOutlined() throws {
        XCTAssertEqual(family(in: try symbolMarkup(Image(material: "star"))), outlined)
        // Unmapped, with a `fill` part: the placeholder, outlined.
        XCTAssertEqual(family(in: try symbolMarkup(Image(systemName: "no.such.symbol.fill"))), outlined)
    }

    /// `.font()` is CSS on the label; the markup's family wins, so the
    /// symbol stays filled. A scale change keeps it filled too. (Sizes:
    /// GTK4SymbolFontSizeTests.)
    func testFontAndScaleKeepAFilledSymbolFilled() throws {
        let sized = try symbolMarkup(Image(systemName: "star.fill").font(.system(size: 40)))
        XCTAssertEqual(family(in: sized), filled, sized)
        for scale in [ImageScale.small, .medium, .large] {
            let markup = try symbolMarkup(Image(systemName: "star.fill").imageScale(scale))
            XCTAssertEqual(family(in: markup), filled, markup)
        }
    }

    func testMarkupHelper() {
        XCTAssertEqual(gtkMaterialSymbolMarkup("star", filled: true),
                       "<span font_family=\"\(filled)\">star</span>")
        XCTAssertEqual(gtkMaterialSymbolMarkup("star", filled: false),
                       "<span font_family=\"\(outlined)\">star</span>")
    }

    // MARK: FontConfig and drawing

    /// After registration, FontConfig resolves both families to themselves,
    /// not to a fallback.
    func testBothFamiliesResolveThroughFontConfig() {
        XCTAssertEqual(fontConfigMatch(outlined), outlined)
        XCTAssertEqual(fontConfigMatch(filled), filled)
    }

    /// The filled star draws more ink than the outlined one, in the same
    /// box, and is solid at its center, where the outline is empty: the
    /// fill really is on.
    func testFilledGlyphHasMoreInk() throws {
        let outline = draw(sized(gtkMaterialSymbolMarkup("star", filled: false)), png: "star-outlined")
        let solid = draw(sized(gtkMaterialSymbolMarkup("star", filled: true)), png: "star-filled")
        XCTAssertGreaterThan(outline.total, 0, "the outlined star didn't draw")
        XCTAssertGreaterThan(solid.total, outline.total * 6 / 5,
                             "filled \(solid.total) vs outlined \(outline.total)")
        XCTAssertGreaterThan(solid.center, 200, "the filled star is hollow at its center")
        XCTAssertLessThan(outline.center, 50, "the outlined star is solid at its center")
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

/// The markup of the symbol label `view` renders.
private func symbolMarkup<V: View>(_ view: V) throws -> String {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let root = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(root))
    defer { g_object_unref(gpointer(root)) }
    func find(_ w: Widget) -> Widget? {
        if gtk_swift_is_label(w) != 0 { return w }
        var c = gtk_widget_get_first_child(w)
        while let x = c {
            if let found = find(x) { return found }
            c = gtk_widget_get_next_sibling(x)
        }
        return nil
    }
    let label = try XCTUnwrap(find(root))
    return String(cString: gtk_label_get_label(OpaquePointer(label)))
}

/// `markup` at 18 pt (24 px at 96 dpi, a large symbol's em).
private func sized(_ markup: String) -> String {
    "<span font_size=\"18pt\">\(markup)</span>"
}

/// The `font_family` a span names.
private func family(in markup: String) -> String? {
    guard let start = markup.range(of: "font_family=\"") else { return nil }
    let rest = markup[start.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
}

/// The family FontConfig matches for `family`.
private func fontConfigMatch(_ family: String) -> String? {
    guard let pattern = family.withCString({ FcNameParse(UnsafePointer(OpaquePointer($0))) }) else { return nil }
    defer { FcPatternDestroy(pattern) }
    let config = FcConfigGetCurrent()
    FcConfigSubstitute(config, pattern, FcMatchPattern)
    FcDefaultSubstitute(pattern)
    var result = FcResultMatch
    guard let match = FcFontMatch(config, pattern, &result) else { return nil }
    defer { FcPatternDestroy(match) }
    var value: UnsafeMutablePointer<FcChar8>?
    guard FcPatternGetString(match, "family", 0, &value) == FcResultMatch, let value else { return nil }
    return String(cString: UnsafeRawPointer(value).assumingMemoryBound(to: CChar.self))
}

/// Alpha drawn by `markup` on a 64 × 64 surface, from a fresh Pango font
/// map, so fonts registered after GTK started are seen: the total, and the
/// alpha at the center of the glyph's ink. With SWIFTOPENUI_SYMBOL_PNG_DIR
/// set, the surface is written there as `<png>.png`.
private func draw(_ markup: String, png: String) -> (total: Int, center: Int) {
    let surface = cairo_image_surface_create(CAIRO_FORMAT_A8, 64, 64)!
    defer { cairo_surface_destroy(surface) }
    let cr = cairo_create(surface)!
    defer { cairo_destroy(cr) }
    let fontMap = pango_cairo_font_map_new()!
    defer { g_object_unref(gpointer(fontMap)) }
    let context = pango_font_map_create_context(fontMap)!
    defer { g_object_unref(gpointer(context)) }
    pango_cairo_update_context(cr, context)
    let layout = pango_layout_new(context)!
    defer { g_object_unref(gpointer(layout)) }
    pango_layout_set_markup(layout, markup, -1)
    pango_cairo_show_layout(cr, layout)
    cairo_surface_flush(surface)
    if let dir = ProcessInfo.processInfo.environment["SWIFTOPENUI_SYMBOL_PNG_DIR"] {
        _ = "\(dir)/\(png).png".withCString { cairo_surface_write_to_png(surface, $0) }
    }
    var inkRect = PangoRectangle()
    pango_layout_get_pixel_extents(layout, &inkRect, nil)
    let stride = Int(cairo_image_surface_get_stride(surface))
    guard let data = cairo_image_surface_get_data(surface) else { return (0, 0) }
    var total = 0
    for i in 0..<(stride * 64) { total += Int(data[i]) }
    let cx = min(63, max(0, Int(inkRect.x + inkRect.width / 2)))
    let cy = min(63, max(0, Int(inkRect.y + inkRect.height / 2)))
    return (total, Int(data[cy * stride + cx]))
}
#endif
