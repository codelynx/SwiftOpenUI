#if os(Linux)
import XCTest
import SwiftOpenUI
import SwiftOpenUISymbols
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A symbol takes its size from the font in effect, times the
/// `.imageScale` ratio relative to `.medium`, with an em of size × 20/14,
/// as in SwiftUI and on Win32 (#412). No font is the same as `.font(.body)`.
/// Issue #422. Win32's tests: Win32IconFontTests.
final class GTK4SymbolFontSizeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
        // As in a full run, where earlier tests draw text first: Pango's
        // font map exists before the symbol fonts are registered.
        if gtk_is_initialized() != 0 {
            let label = gtk_label_new("text")!
            g_object_ref_sink(gpointer(label))
            var ink = PangoRectangle()
            pango_layout_get_pixel_extents(gtk_label_get_layout(OpaquePointer(label)), &ink, nil)
            g_object_unref(gpointer(label))
        }
        gtkRegisterBundledIconFonts()
    }

    func testNoFontIsTheSameAsBody() throws {
        let plain = try measureSymbol(Image(systemName: "star.fill"))
        let body = try measureSymbol(Image(systemName: "star.fill").font(.body))
        XCTAssertEqual(plain.em, body.em, accuracy: 0.01)
        XCTAssertEqual(plain.em, Double(ImageScale.medium.pointSize), accuracy: 0.01)
        XCTAssertEqual(plain.ink.height, body.ink.height)
        XCTAssertEqual(plain.box.height, body.box.height)
    }

    func testFontSizesTheGlyphAndItsBox() throws {
        let plain = try measureSymbol(Image(systemName: "star.fill"))
        let big = try measureSymbol(Image(systemName: "star.fill").font(.system(size: 40)))
        XCTAssertEqual(big.em, 40 * 20 / 14, accuracy: 0.01)
        // One glyph about an em wide: the name's ligature fired, rather
        // than the letters "star" being drawn as text.
        XCTAssertEqual(big.glyphs, 1, "the symbol drew as text")
        XCTAssertLessThan(Double(big.ink.width), big.em * 1.2, "the symbol drew as text")
        // The ink grows with the em (40 / 14 of the plain one).
        XCTAssertEqual(Double(big.ink.height) / Double(plain.ink.height), 40.0 / 14, accuracy: 0.25)
        XCTAssertGreaterThan(big.ink.width, plain.ink.width * 2)
        // The box holds the glyph: nothing is clipped.
        XCTAssertGreaterThanOrEqual(big.box.width, Int(big.ink.x + big.ink.width))
        XCTAssertGreaterThanOrEqual(big.box.height, Int(big.ink.y + big.ink.height))
        XCTAssertGreaterThan(big.box.height, plain.box.height * 2)
    }

    func testTextStylesSizeTheSymbol() throws {
        let title = try measureSymbol(Image(systemName: "star").font(.title))
        let caption = try measureSymbol(Image(systemName: "star").font(.caption))
        XCTAssertEqual(title.em, 24 * 20 / 14, accuracy: 0.01)
        XCTAssertEqual(caption.em, 12 * 20 / 14, accuracy: 0.01)
    }

    func testImageScaleIsRelativeToTheFont() throws {
        for (font, size) in [(Font.body, 14.0), (.system(size: 40), 40)] {
            let ems = try [ImageScale.small, .medium, .large].map {
                try measureSymbol(Image(systemName: "star").imageScale($0).font(font)).em
            }
            for (em, scale) in zip(ems, [ImageScale.small, .medium, .large]) {
                XCTAssertEqual(em, size * Double(scale.pointSize) / 14, accuracy: 0.01, "\(font) \(scale)")
            }
            XCTAssertLessThan(ems[0], ems[1])
            XCTAssertLessThan(ems[1], ems[2])
        }
    }

    /// A font on a container reaches the symbols inside it; the innermost
    /// font wins.
    func testContainerFontReachesNestedSymbols() throws {
        let nested = try measureSymbol(HStack { Image(systemName: "star") }.font(.system(size: 40)))
        XCTAssertEqual(nested.em, 40 * 20 / 14, accuracy: 0.01)
        let inner = try measureSymbol(
            HStack { Image(systemName: "star").font(.caption) }.font(.system(size: 40)))
        XCTAssertEqual(inner.em, 12 * 20 / 14, accuracy: 0.01)
    }

    /// Fonts registered after Pango's font map exists still reach new
    /// labels: here the map draws a label before registering again (in a
    /// filtered run, before the first registration).
    func testRegistrationReachesAnExistingFontMap() throws {
        _ = try measureSymbol(Text("before"))
        gtkRegisterBundledIconFonts()
        for view in [AnyView(Image(systemName: "star")), AnyView(Image(systemName: "star.fill").font(.system(size: 40)))] {
            let symbol = try measureSymbol(view)
            XCTAssertEqual(symbol.glyphs, 1, "the symbol drew as text")
        }
    }

    func testAResizedSymbolKeepsItsFamily() throws {
        let filled = try measureSymbol(Image(systemName: "star.fill").font(.system(size: 40)))
        XCTAssertEqual(filled.family, MaterialSymbolsResources.roundedFilledFamilyName)
        let outlined = try measureSymbol(Image(systemName: "star").font(.title))
        XCTAssertEqual(outlined.family, MaterialSymbolsResources.roundedRegularFamilyName)
        let material = try measureSymbol(Image(material: "star").font(.system(size: 40)))
        XCTAssertEqual(material.em, 40 * 20 / 14, accuracy: 0.01)
        XCTAssertEqual(material.family, MaterialSymbolsResources.roundedRegularFamilyName)
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct SymbolMeasure {
    /// The em the label's layout draws at, in px.
    var em: Double
    /// The glyph's ink, in layout px.
    var ink: PangoRectangle
    /// The label's natural size.
    var box: (width: Int, height: Int)
    var family: String?
    /// Glyphs the layout shapes: 1 when the name's ligature fires.
    var glyphs: Int
}

/// Render `view` in a window (so its CSS applies) and measure its symbol.
private func measureSymbol<V: View>(_ view: V) throws -> SymbolMeasure {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let window = gtk_window_new()!
    defer { gtk_swift_window_destroy(window) }
    let root = widgetFromOpaque(gtkRenderView(view))
    gtk_window_set_child(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GtkWindow.self), root)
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
    let layout = gtk_label_get_layout(OpaquePointer(label))!
    var ink = PangoRectangle()
    pango_layout_get_pixel_extents(layout, &ink, nil)
    var natW: gint = 0, natH: gint = 0
    gtk_widget_measure(label, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natW, nil, nil)
    gtk_widget_measure(label, GTK_ORIENTATION_VERTICAL, -1, nil, &natH, nil, nil)
    let markup = String(cString: gtk_label_get_label(OpaquePointer(label)))
    var glyphs = 0
    var run = pango_layout_get_line_readonly(layout, 0)?.pointee.runs
    while let r = run {
        glyphs += Int(r.pointee.data.assumingMemoryBound(to: PangoGlyphItem.self).pointee.glyphs.pointee.num_glyphs)
        run = r.pointee.next
    }
    return SymbolMeasure(em: layoutEm(layout), ink: ink,
                         box: (Int(natW), Int(natH)), family: family(in: markup), glyphs: glyphs)
}

/// The pixel size the layout's text is set at: the context font's, unless
/// an attribute on the text sets it.
private func layoutEm(_ layout: OpaquePointer) -> Double {
    let base = pango_context_get_font_description(pango_layout_get_context(layout))
    var size = Double(pango_font_description_get_size(base))
    if pango_font_description_get_size_is_absolute(base) == 0 { size = size * 96 / 72 }
    if let attrs = pango_layout_get_attributes(layout),
       let iter = pango_attr_list_get_iterator(attrs) {
        defer { pango_attr_iterator_destroy(iter) }
        for type in [PANGO_ATTR_SIZE, PANGO_ATTR_ABSOLUTE_SIZE] {
            if let attr = pango_attr_iterator_get(iter, type) {
                let value = Double(UnsafeMutableRawPointer(attr)
                    .assumingMemoryBound(to: PangoAttrSize.self).pointee.size)
                size = type == PANGO_ATTR_SIZE ? value * 96 / 72 : value
            }
        }
    }
    return size / Double(PANGO_SCALE)
}

/// The `font_family` a span names.
private func family(in markup: String) -> String? {
    guard let start = markup.range(of: "font_family=\"") else { return nil }
    let rest = markup[start.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
}
#endif
