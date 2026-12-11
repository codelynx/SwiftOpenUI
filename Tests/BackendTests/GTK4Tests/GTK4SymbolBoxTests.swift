#if os(Linux)
import XCTest
import SwiftOpenUI
import SwiftOpenUISymbols
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A symbol's box is one em square, with its glyph centred and unclipped,
/// as on Web (#426): a body-size symbol takes 20 px in a stack, not its
/// text line's 24. Sizes: GTK4SymbolFontSizeTests.
final class GTK4SymbolBoxTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        _ = gtk_init_check()
        gtkRegisterBundledIconFonts()
    }

    /// (case, view, em in px)
    private let cases: [(String, AnyView, Double)] = [
        ("no font", AnyView(Image(systemName: "star.fill")), 20),
        (".title", AnyView(Image(systemName: "star.fill").font(.title)), 24 * 20 / 14),
        ("40 pt", AnyView(Image(systemName: "star.fill").font(.system(size: 40))), 40 * 20 / 14),
        ("40 pt small", AnyView(Image(systemName: "star.fill").imageScale(.small).font(.system(size: 40))),
         40 * Double(ImageScale.small.pointSize) / 14),
        ("40 pt large", AnyView(Image(systemName: "star.fill").imageScale(.large).font(.system(size: 40))),
         40 * Double(ImageScale.large.pointSize) / 14),
        ("gear", AnyView(Image(systemName: "gear")), 20),
        ("material", AnyView(Image(material: "favorite").font(.title)), 24 * 20 / 14),
    ]

    func testTheBoxIsOneEmSquare() throws {
        for (name, view, em) in cases {
            let m = try measureBox(view)
            XCTAssertEqual(m.box.width, em.rounded(.up), accuracy: 1, "\(name) box \(m.box)")
            XCTAssertEqual(m.box.height, em.rounded(.up), accuracy: 1, "\(name) box \(m.box)")
        }
    }

    func testTheGlyphFitsAndIsCentred() throws {
        for (name, view, _) in cases {
            let m = try measureBox(view)
            let top = m.ink.minY - m.box.minY, bottom = m.box.maxY - m.ink.maxY
            let left = m.ink.minX - m.box.minX, right = m.box.maxX - m.ink.maxX
            XCTAssertGreaterThanOrEqual(min(top, bottom, left, right), 0, "\(name) clipped: box \(m.box) ink \(m.ink)")
            XCTAssertEqual(top, bottom, accuracy: 2, "\(name) not centred vertically: box \(m.box) ink \(m.ink)")
            XCTAssertEqual(left, right, accuracy: 2, "\(name) not centred horizontally: box \(m.box) ink \(m.ink)")
        }
    }

    /// Between two Texts, a body-size symbol adds one em (20 px), not its
    /// text line's height.
    func testASymbolInAStackAddsOneEm() throws {
        let without = try measureBox(VStack(spacing: 0) { Text("above"); Text("below") }, needsSymbol: false)
        let with = try measureBox(VStack(spacing: 0) { Text("above"); Image(systemName: "star.fill"); Text("below") })
        XCTAssertEqual(with.root.height - without.root.height, 20, accuracy: 1)
    }

    func testABoxedSymbolKeepsItsFamily() throws {
        let filled = try measureBox(Image(systemName: "star.fill").font(.system(size: 40)))
        XCTAssertTrue(filled.markup.contains(MaterialSymbolsResources.roundedFilledFamilyName), filled.markup)
        let outlined = try measureBox(Image(systemName: "star").font(.system(size: 40)))
        XCTAssertFalse(outlined.markup.contains("Filled"), outlined.markup)
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private struct BoxMeasure {
    /// The symbol's box and its glyph's ink, in window coordinates.
    var box: CGRectLike
    var ink: CGRectLike
    /// The rendered view's own allocation.
    var root: CGRectLike
    var markup: String
}

private struct CGRectLike: CustomStringConvertible {
    var x, y, width, height: Double
    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var description: String { "(\(x), \(y), \(width) × \(height))" }
}

private func windowPointer(_ w: Widget) -> UnsafeMutablePointer<GtkWindow> {
    UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkWindow.self)
}

/// Present `view` in a window, let it allocate, and measure its symbol.
private func measureBox<V: View>(_ view: V, needsSymbol: Bool = true) throws -> BoxMeasure {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let content = widgetFromOpaque(gtkRenderView(view))
    // Top-left, at its natural size.
    gtk_widget_set_halign(content, GTK_ALIGN_START)
    gtk_widget_set_valign(content, GTK_ALIGN_START)
    let window = gtk_window_new()!
    gtk_window_set_default_size(windowPointer(window), 300, 300)
    gtk_window_set_child(windowPointer(window), content)
    gtk_window_present(windowPointer(window))
    defer {
        gtk_window_destroy(windowPointer(window))
        for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
    }
    var iterations = 0
    while gtk_widget_get_width(content) == 0, iterations < 1000 {
        _ = g_main_context_iteration(nil, 0)
        iterations += 1
    }
    guard gtk_widget_get_width(content) > 0 else {
        throw XCTSkip("window never allocated (no compositor?)")
    }
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }

    let root = try bounds(content, in: window)
    guard let label = findSymbolLabel(content) else {
        if needsSymbol { XCTFail("no symbol label") }
        return BoxMeasure(box: root, ink: root, root: root, markup: "")
    }
    // The box: the nearest widget carrying the symbol's scale marker.
    var boxWidget = label
    var w: Widget? = label
    while let x = w {
        let gobject = UnsafeMutableRawPointer(x).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(gobject, "swiftopenui-symbol-scale-ratio") != nil { boxWidget = x; break }
        w = gtk_widget_get_parent(x)
    }
    let labelBounds = try bounds(label, in: window)
    var ink = PangoRectangle()
    pango_layout_get_extents(gtk_label_get_layout(OpaquePointer(label)), &ink, nil)
    var ox: gint = 0, oy: gint = 0
    gtk_label_get_layout_offsets(OpaquePointer(label), &ox, &oy)
    let scale = Double(PANGO_SCALE)
    let inkRect = CGRectLike(
        x: labelBounds.x + Double(ox) + Double(ink.x) / scale,
        y: labelBounds.y + Double(oy) + Double(ink.y) / scale,
        width: Double(ink.width) / scale, height: Double(ink.height) / scale)
    return BoxMeasure(box: try bounds(boxWidget, in: window), ink: inkRect, root: root,
                      markup: String(cString: gtk_label_get_label(OpaquePointer(label))))
}

private func bounds(_ widget: Widget, in window: Widget) throws -> CGRectLike {
    var r = graphene_rect_t()
    guard gtk_widget_compute_bounds(widget, window, &r) != 0 else {
        throw XCTSkip("no bounds")
    }
    return CGRectLike(x: Double(r.origin.x), y: Double(r.origin.y),
                      width: Double(r.size.width), height: Double(r.size.height))
}

private func findSymbolLabel(_ w: Widget) -> Widget? {
    if gtk_swift_is_label(w) != 0,
       String(cString: gtk_label_get_label(OpaquePointer(w))).hasPrefix("<span font_family=") {
        return w
    }
    var c = gtk_widget_get_first_child(w)
    while let x = c {
        if let found = findSymbolLabel(x) { return found }
        c = gtk_widget_get_next_sibling(x)
    }
    return nil
}
#endif
