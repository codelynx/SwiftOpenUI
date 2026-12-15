import CGTK
import CGTKBridge
import Foundation

/// Process-wide sink for pointer motion/button events from the windows
/// `GTK4Backend` opens. A host installs handlers here; the backend attaches a
/// `GtkEventControllerMotion` and a `GtkGestureClick` to each top-level window
/// and forwards normalized updates.
///
/// This is the GTK4 counterpart to a global pointer monitor (AppKit's
/// `NSEvent.addGlobalMonitorForEvents`), scoped window-local: it reports while
/// the pointer is over one of the app's windows. Coordinates are normalized to
/// the window: `x` 0…1 left→right, `y` 0…1 bottom→top (y flipped from GTK's
/// top-left origin so it matches screen-up conventions). `pressed` is the
/// primary-button state.
///
/// The sink is `@MainActor`-isolated: handlers are installed from, stored on,
/// and read on the GTK main thread (which is the main actor's thread — the one
/// running the GLib main loop under ``GTK4Backend/run(_:)``). Isolation is
/// enforced in the type system rather than documented by convention, so there
/// is no way to install off-thread and race the motion/click callbacks.
@MainActor
public enum GTK4PointerTracking {

    /// Normalized (x, y) move handler. Set via ``install(onMove:onButton:)``.
    static var onMove: ((Double, Double) -> Void)?

    /// Primary-button state handler (`true` = pressed).
    static var onButton: ((Bool) -> Void)?

    /// Install the pointer sink. Existing windows created before this call are
    /// not retrofitted, but the app's main `WindowGroup` window attaches its
    /// controllers at creation and forwards to whatever is installed here, so
    /// installing before or after `run(_:)` both work.
    ///
    /// - Parameters:
    ///   - onMove: Called with normalized `(x, y)` on pointer motion.
    ///   - onButton: Called with the primary-button state on press/release.
    public static func install(
        onMove: @escaping (Double, Double) -> Void,
        onButton: @escaping (Bool) -> Void
    ) {
        self.onMove = onMove
        self.onButton = onButton
    }
}

/// Attach motion + click controllers to `widget` (a top-level window) that
/// forward to ``GTK4PointerTracking``. Called by the window-creating paths on
/// the GTK main thread.
///
/// The controller callbacks are `@convention(c)` (no captured context) and run
/// on the GTK main thread, so they read the `@MainActor`-isolated sink via
/// `MainActor.assumeIsolated` — asserting the known-true main-thread invariant
/// rather than hopping actors from a C callback.
///
/// The function itself is `nonisolated`: it only attaches controllers (it never
/// touches the isolated sink directly) and is called from the backend's
/// window-creation paths, which already run on the GTK main thread. Keeping it
/// unisolated avoids forcing `@MainActor` onto those call sites; the race-prone
/// surface (the handler storage) stays isolated on the enum.
func gtkAttachPointerTracking(to widget: UnsafeMutablePointer<GtkWidget>) {
    // Motion: coordinates are in the controlled widget's space; normalize by its
    // current allocation. The widget pointer rides as user_data so the handler
    // can read the live size.
    guard let motion = gtk_event_controller_motion_new() else { return }
    g_signal_connect_data(
        gpointer(motion), "motion",
        unsafeBitCast({ (_: OpaquePointer?, x: Double, y: Double, ud: gpointer?) in
            guard let ud else { return }
            let w: UnsafeMutablePointer<GtkWidget> = ud.assumingMemoryBound(to: GtkWidget.self)
            let width: Double = Double(gtk_widget_get_width(w))
            let height: Double = Double(gtk_widget_get_height(w))
            guard width > 0, height > 0 else { return }
            let nx: Double = min(max(x / width, 0), 1)
            // Flip Y so 1 = top (GTK's origin is top-left).
            let ny: Double = min(max(1 - y / height, 0), 1)
            MainActor.assumeIsolated { GTK4PointerTracking.onMove?(nx, ny) }
        } as @convention(c) (OpaquePointer?, Double, Double, gpointer?) -> Void,
        to: GCallback.self),
        gpointer(widget), nil,
        GConnectFlags(rawValue: 0)
    )
    gtk_widget_add_controller(widget, motion)

    // Primary-button state. A window-level GtkGestureClick in the default
    // (bubble) phase sees presses not consumed by an interactive child — enough
    // for a baseline Mouse.Click; motion (x/y) is the fully-covered case.
    guard let click = gtk_gesture_click_new() else { return }
    gtk_swift_gesture_single_set_button(click, 1) // primary button
    g_signal_connect_data(
        gpointer(click), "pressed",
        unsafeBitCast({ (_: gpointer?, _: gint, _: Double, _: Double, _: gpointer?) in
            MainActor.assumeIsolated { GTK4PointerTracking.onButton?(true) }
        } as @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void,
        to: GCallback.self),
        nil, nil,
        GConnectFlags(rawValue: 0)
    )
    g_signal_connect_data(
        gpointer(click), "released",
        unsafeBitCast({ (_: gpointer?, _: gint, _: Double, _: Double, _: gpointer?) in
            MainActor.assumeIsolated { GTK4PointerTracking.onButton?(false) }
        } as @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void,
        to: GCallback.self),
        nil, nil,
        GConnectFlags(rawValue: 0)
    )
    gtk_swift_add_gesture(widget, click)
}
