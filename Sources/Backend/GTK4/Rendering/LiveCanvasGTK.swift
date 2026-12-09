import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation

// GTK4 rendering for `LiveCanvas`: a GtkDrawingArea that redraws itself from a
// per-frame tick callback instead of a view-host rebuild. Declared an opaque
// leaf keyed on the view's `signature` so the narrow diff path reuses the one
// drawing widget across unrelated host rebuilds; the tick callback queues draws
// at the requested rate, so a live readout animates without re-evaluating — and
// thereby flickering or refocusing — the rest of the window.

/// Holds the draw closure and the frame-rate throttle for a `LiveCanvas` widget.
private final class LiveCanvasBox {
    let renderer: (DrawingContext, CGSize) -> Void
    let minIntervalUsec: Int64
    var lastDrawUsec: Int64

    init(renderer: @escaping (DrawingContext, CGSize) -> Void, framesPerSecond: Double) {
        self.renderer = renderer
        let fps: Double = framesPerSecond > 0 ? framesPerSecond : 30
        self.minIntervalUsec = Int64(1_000_000.0 / fps)
        self.lastDrawUsec = 0
    }
}

/// Frame-clock tick: queues a redraw at most once per throttle interval. Fires
/// at the display rate while mapped, auto-removed when the widget is unmapped.
private let liveCanvasTick: GtkTickCallback = { widget, _, userData in
    guard let widget = widget, let userData = userData else { return 0 } // G_SOURCE_REMOVE
    let box: LiveCanvasBox = Unmanaged<LiveCanvasBox>.fromOpaque(userData).takeUnretainedValue()
    let now: Int64 = Int64(g_get_monotonic_time())
    if now - box.lastDrawUsec >= box.minIntervalUsec {
        box.lastDrawUsec = now
        gtk_widget_queue_draw(widget)
    }
    return 1 // G_SOURCE_CONTINUE
}

/// Release one retained reference to the box (shared destroy notify for both the
/// draw func and the tick callback).
private let liveCanvasReleaseBox: GDestroyNotify = { userData in
    guard let userData = userData else { return }
    Unmanaged<LiveCanvasBox>.fromOpaque(userData).release()
}

extension LiveCanvas: GTKOpaqueLeaf {
    public var gtkStateSignature: AnyHashable { signature }
}

extension LiveCanvas: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let area: UnsafeMutablePointer<GtkWidget> = gtk_drawing_area_new()!
        gtk_widget_set_hexpand(area, 1)
        gtk_widget_set_vexpand(area, 1)

        // One box, retained twice: the draw func and the tick callback each own a
        // reference released by their own destroy notify. Retaining twice means a
        // tick firing during teardown cannot read a freed box — the draw func's
        // reference keeps it alive until both notifies have run.
        let box: LiveCanvasBox = LiveCanvasBox(renderer: renderer, framesPerSecond: framesPerSecond)
        let drawPtr: UnsafeMutableRawPointer = Unmanaged.passRetained(box).toOpaque()
        let tickPtr: UnsafeMutableRawPointer = Unmanaged.passRetained(box).toOpaque()

        gtk_swift_drawing_area_set_draw_func(
            area,
            { (_: UnsafeMutablePointer<GtkWidget>?,
               cr: OpaquePointer?,
               w: gint, h: gint,
               userData: gpointer?) in
                guard let cr = cr, let userData = userData else { return }
                let box: LiveCanvasBox = Unmanaged<LiveCanvasBox>.fromOpaque(userData).takeUnretainedValue()
                let context: DrawingContext = DrawingContext(cr: cr)
                box.renderer(context, CGSize(width: CGFloat(w), height: CGFloat(h)))
            },
            drawPtr,
            liveCanvasReleaseBox
        )

        _ = gtk_widget_add_tick_callback(area, liveCanvasTick, tickPtr, liveCanvasReleaseBox)

        return opaqueFromWidget(area)
    }
}
