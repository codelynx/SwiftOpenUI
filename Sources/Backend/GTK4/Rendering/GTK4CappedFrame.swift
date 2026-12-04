import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Capped flexible frame

/// Data keys for the cap of a `.frame(maxWidth:)`/`.frame(maxHeight:)` whose
/// content expands: the frame is flexible up to the cap, stored as cap + 1.
let gtkSwiftFrameMaxWidthKey = "gtk-swift-frame-max-width"
let gtkSwiftFrameMaxHeightKey = "gtk-swift-frame-max-height"

/// The cap along the axis a flexible frame grows to, if it has one.
func gtkFrameCap(_ widget: UnsafeMutablePointer<GtkWidget>, horizontal: Bool) -> Int? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    let key = horizontal ? gtkSwiftFrameMaxWidthKey : gtkSwiftFrameMaxHeightKey
    guard let raw = g_object_get_data(gobject, key) else { return nil }
    return Int(bitPattern: raw) - 1
}

private final class CappedFrameContext {
    let maxWidth: Int?
    let maxHeight: Int?
    let alignment: Alignment
    init(maxWidth: Int?, maxHeight: Int?, alignment: Alignment) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.alignment = alignment
    }
}

private let cappedFrameContextKey = "swiftopenui-capped-frame-context"

private func cappedFrameContext(_ widget: UnsafeMutablePointer<GtkWidget>) -> CappedFrameContext? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let ptr = g_object_get_data(gobject, cappedFrameContextKey) else { return nil }
    return Unmanaged<CappedFrameContext>.fromOpaque(ptr).takeUnretainedValue()
}

/// A frame that grows with its expanding content up to `maxWidth` and/or
/// `maxHeight`, as SwiftUI's `Color.blue.frame(maxWidth: 100)` does. It
/// expands, so a stack can treat it as flexible, and records its cap for the
/// stack's split. Given more than the cap, it places the content at the cap,
/// by `alignment`.
func gtkCappedFlexibleFrame(
    child: UnsafeMutablePointer<GtkWidget>,
    maxWidth: Int?,
    maxHeight: Int?,
    alignment: Alignment
) -> UnsafeMutablePointer<GtkWidget> {
    let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    let gobject = UnsafeMutableRawPointer(wrapper).assumingMemoryBound(to: GObject.self)
    let ctx = CappedFrameContext(maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment)
    g_object_set_data_full(gobject, cappedFrameContextKey, Unmanaged.passRetained(ctx).toOpaque()) {
        Unmanaged<CappedFrameContext>.fromOpaque($0!).release()
    }
    if let maxWidth {
        g_object_set_data(gobject, gtkSwiftFrameMaxWidthKey, UnsafeMutableRawPointer(bitPattern: max(0, maxWidth) + 1))
    }
    if let maxHeight {
        g_object_set_data(gobject, gtkSwiftFrameMaxHeightKey, UnsafeMutableRawPointer(bitPattern: max(0, maxHeight) + 1))
    }
    gtk_widget_set_hexpand(wrapper, gtk_widget_get_hexpand(child))
    gtk_widget_set_vexpand(wrapper, gtk_widget_get_vexpand(child))
    gtk_widget_set_halign(child, GTK_ALIGN_FILL)
    gtk_widget_set_valign(child, GTK_ALIGN_FILL)
    gtk_box_append(boxPointer(wrapper), child)
    let manager = gtk_swift_custom_layout_new(
        cappedFrameRequestModeCallback, cappedFrameMeasureCallback, cappedFrameAllocateCallback)!
    gtk_swift_widget_set_layout_manager(wrapper, manager)
    return wrapper
}

private let cappedFrameRequestModeCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?
) -> GtkSizeRequestMode = { _ in GTK_SIZE_REQUEST_CONSTANT_SIZE }

private let cappedFrameMeasureCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, orientation, _, minOut, natOut, minBase, natBase in
    minBase?.pointee = -1
    natBase?.pointee = -1
    guard let wrapper = widget, let child = gtk_widget_get_first_child(wrapper) else { return }
    var mn: gint = 0, nt: gint = 0
    gtk_widget_measure(child, orientation, -1, &mn, &nt, nil, nil)
    let cap = orientation == GTK_ORIENTATION_HORIZONTAL
        ? cappedFrameContext(wrapper)?.maxWidth : cappedFrameContext(wrapper)?.maxHeight
    if let cap { nt = max(mn, min(nt, gint(cap))) }
    minOut?.pointee = mn
    natOut?.pointee = nt
}

private let cappedFrameAllocateCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, height, _ in
    guard let wrapper = widget, let child = gtk_widget_get_first_child(wrapper),
          let ctx = cappedFrameContext(wrapper) else { return }
    var mw: gint = 0, mh: gint = 0
    gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, &mw, nil, nil, nil)
    gtk_widget_measure(child, GTK_ORIENTATION_VERTICAL, -1, &mh, nil, nil, nil)
    let w = ctx.maxWidth.map { max(Int(mw), min(Int(width), $0)) } ?? Int(width)
    let h = ctx.maxHeight.map { max(Int(mh), min(Int(height), $0)) } ?? Int(height)
    // 0 leading/top, 1 center, 2 trailing/bottom.
    let (hPos, vPos): (Int, Int)
    switch ctx.alignment {
    case .topLeading: (hPos, vPos) = (0, 0)
    case .top: (hPos, vPos) = (1, 0)
    case .topTrailing: (hPos, vPos) = (2, 0)
    case .leading: (hPos, vPos) = (0, 1)
    case .center: (hPos, vPos) = (1, 1)
    case .trailing: (hPos, vPos) = (2, 1)
    case .bottomLeading: (hPos, vPos) = (0, 2)
    case .bottom: (hPos, vPos) = (1, 2)
    case .bottomTrailing: (hPos, vPos) = (2, 2)
    }
    let x = (Int(width) - w) * hPos / 2
    let y = (Int(height) - h) * vPos / 2
    gtk_swift_allocate_child(child, gint(x), gint(y), gint(w), gint(h), -1)
}
