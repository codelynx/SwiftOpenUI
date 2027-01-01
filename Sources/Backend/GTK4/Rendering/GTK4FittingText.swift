import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Text in a frame with a height (#553)
//
// SwiftUI shows as many lines of a Text as fit the height it is offered, at
// least one, and "…" if some are missing. A GtkLabel always asks for all its
// lines. So a frame tells the label in it how high it may be, and the label's
// number of lines follows, whatever its font becomes.

/// Many more lines than a Text has: with "…", a GtkLabel wraps only if it has
/// a number of lines.
let gtkAnyNumberOfLines: gint = 10000

private let gtkFittingTextKey = "swiftopenui-fitting-text"

private final class GTKFittingText {
    /// The height for the lines, in pixels.
    let height: Int
    /// The label's own limit, -1 for none, and the number of lines it was
    /// given here. Another number since then is a new limit.
    var limit: gint
    var given: gint = -2
    init(height: Int, limit: gint) { (self.height, self.limit) = (height, limit) }

    static func of(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKFittingText? {
        g_object_get_data(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self), gtkFittingTextKey)
            .map { Unmanaged<GTKFittingText>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Give the label the lines that fit. This asks for a layout only if the
    /// number changes, as with a new font.
    func update(_ label: UnsafeMutablePointer<GtkWidget>) {
        let label = OpaquePointer(label)
        guard gtk_label_get_wrap(label) != 0 else { return }
        if gtk_label_get_lines(label) != given { limit = gtk_label_get_lines(label) }
        guard let layout = gtk_label_get_layout(label), let line = pango_layout_get_line_readonly(layout, 0) else { return }
        var extents = PangoRectangle()
        pango_layout_line_get_extents(line, nil, &extents)
        guard extents.height > 0 else { return }
        let fitting = max(1, gint(height * Int(PANGO_SCALE) / Int(extents.height)))
        let lines = limit > 0 ? min(limit, fitting) : fitting
        if lines != gtk_label_get_lines(label) { gtk_label_set_lines(label, lines) }
        given = lines
        if gtk_label_get_ellipsize(label) == PANGO_ELLIPSIZE_NONE {
            gtk_label_set_ellipsize(label, PANGO_ELLIPSIZE_END)
        }
    }
}

/// If `content` is a Text, padded or not, have it show only the lines that fit
/// in `height`. One of a fixed size keeps it.
func gtkFitText(of content: UnsafeMutablePointer<GtkWidget>, to height: Double?) {
    guard let height, height.isFinite else { return }
    var label = content
    while gtk_swift_is_label(label) == 0 {
        guard gtkHasNoHeightOfItsOwn(label),
              ["GtkBox", "SwiftOpenUIClipBox"].contains(String(cString: g_type_name(gtk_swift_get_widget_type(label)))),
              let child = gtk_widget_get_first_child(label), gtk_widget_get_next_sibling(child) == nil else { return }
        label = child
    }
    guard gtkHasNoHeightOfItsOwn(label), GTKFittingText.of(label) == nil else { return }
    // What is above and below the text.
    var whole: gint = 0, text: gint = 0
    gtk_widget_measure(content, GTK_ORIENTATION_VERTICAL, -1, &whole, nil, nil, nil)
    gtk_widget_measure(label, GTK_ORIENTATION_VERTICAL, -1, &text, nil, nil, nil)
    let around = Int(whole - text + gtk_widget_get_margin_top(label) + gtk_widget_get_margin_bottom(label))

    let fitting = GTKFittingText(height: max(0, Int(height.rounded()) - around),
                                 limit: gtk_label_get_lines(OpaquePointer(label)))
    g_object_set_data_full(UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self), gtkFittingTextKey,
                           Unmanaged.passRetained(fitting).toOpaque()) {
        Unmanaged<GTKFittingText>.fromOpaque($0!).release()
    }
    fitting.update(label)
    gtkLayOutShortenedText(label)
}

/// Lay out a label that may be shortened. It is no wider than its text: GTK
/// has every label with an ellipsis mode ask for about three characters, which
/// puts a "0" out of the middle of its frame.
func gtkLayOutShortenedText(_ label: UnsafeMutablePointer<GtkWidget>) {
    gtk_swift_widget_set_layout_manager(label, gtk_swift_custom_layout_new(
        { gtk_swift_class_request_mode($0) },
        { widget, orientation, forSize, minimum, natural, minimumBaseline, naturalBaseline in
            GTKFittingText.of(widget!)?.update(widget!)
            gtk_swift_class_measure(widget, orientation, forSize, minimum, natural, minimumBaseline, naturalBaseline)
            guard orientation == GTK_ORIENTATION_HORIZONTAL,
                  let whole = gtk_label_get_layout(OpaquePointer(widget!)).flatMap({ pango_layout_copy($0) }) else { return }
            defer { g_object_unref(gpointer(whole)) }
            pango_layout_set_width(whole, -1)
            pango_layout_set_ellipsize(whole, PANGO_ELLIPSIZE_NONE)
            var width: gint = 0
            pango_layout_get_pixel_size(whole, &width, nil)
            minimum!.pointee = min(minimum!.pointee, width)
            natural!.pointee = min(natural!.pointee, width)
        },
        { widget, width, height, baseline in gtk_swift_class_allocate(widget, width, height, baseline) }))
}

private func gtkHasNoHeightOfItsOwn(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    var height: gint = -1
    gtk_widget_get_size_request(widget, nil, &height)
    return height < 0
}
