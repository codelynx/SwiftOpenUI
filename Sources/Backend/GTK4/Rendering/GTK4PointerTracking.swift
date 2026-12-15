import CGTK
import CGTKBridge
import Foundation

/// Process-wide sink for pointer motion/button events from the windows
/// `GTK4Backend` opens. A host installs handlers here; the backend attaches a
/// `GtkEventControllerMotion` and a capture-phase legacy controller to each
/// top-level window and forwards normalized updates, each tagged with the
/// window it came from.
///
/// This is the GTK4 counterpart to a global pointer monitor (AppKit's
/// `NSEvent.addGlobalMonitorForEvents`), scoped window-local: it reports while
/// the pointer is over one of the app's windows. Coordinates are normalized to
/// the originating window: `x` 0…1 left→right, `y` 0…1 bottom→top (y flipped
/// from GTK's top-left origin so it matches screen-up conventions). `pressed`
/// is the primary-button state.
///
/// Every callback carries a `windowID` — `Int(bitPattern:)` of the window, the
/// same identifier the backend uses to scope keyboard shortcuts — so a host
/// with more than one window open can tell which window an update came from.
///
/// The sink is `@MainActor`-isolated: handlers are installed from, stored on,
/// and read on the GTK main thread (the main actor's thread running the GLib
/// main loop under ``GTK4Backend/run(_:)``). Isolation is enforced in the type
/// system rather than documented by convention, so there is no way to install
/// off-thread and race the controller callbacks.
@MainActor
public enum GTK4PointerTracking {

    /// Pointer-move handler: `(windowID, x, y)` with normalized coordinates.
    /// Set via ``install(onMove:onButton:)``.
    static var onMove: ((Int, Double, Double) -> Void)?

    /// Primary-button handler: `(windowID, pressed)`.
    static var onButton: ((Int, Bool) -> Void)?

    /// Install the pointer sink. Existing windows created before this call are
    /// not retrofitted, but the app's main `WindowGroup` window attaches its
    /// controllers at creation and forwards to whatever is installed here, so
    /// installing before or after `run(_:)` both take effect.
    ///
    /// This method is `@MainActor`-isolated. In a package built in the Swift 5
    /// language mode, top-level code in `main.swift` is not main-actor-isolated,
    /// so a direct call there before `run(_:)` fails to compile ("call to main
    /// actor-isolated static method … in a synchronous nonisolated context").
    /// Wrap it in `MainActor.assumeIsolated` (GTK already runs on the main
    /// thread, so the assertion holds):
    ///
    /// ```swift
    /// MainActor.assumeIsolated {
    ///     GTK4PointerTracking.install(
    ///         onMove: { id, x, y in … },
    ///         onButton: { id, pressed in … }
    ///     )
    /// }
    /// backend.run(app)
    /// ```
    ///
    /// - Parameters:
    ///   - onMove: Called with `(windowID, x, y)` on pointer motion, coordinates
    ///     normalized to the originating window.
    ///   - onButton: Called with `(windowID, pressed)` on primary-button
    ///     press/release.
    public static func install(
        onMove: @escaping (Int, Double, Double) -> Void,
        onButton: @escaping (Int, Bool) -> Void
    ) {
        self.onMove = onMove
        self.onButton = onButton
    }
}

/// Normalize a pointer position within a widget's allocation: `x`/`y` are in the
/// widget's own coordinate space, `width`/`height` its current allocation.
/// Returns `x` 0…1 left→right and `y` 0…1 bottom→top (flipped from GTK's
/// top-left origin), both clamped to `[0, 1]`, or `nil` when the allocation is
/// degenerate (zero/negative size). Pure — unit-tested in BackendTests.
func gtkNormalizePointer(
    x: Double,
    y: Double,
    width: Double,
    height: Double
) -> (x: Double, y: Double)? {
    guard width > 0, height > 0 else { return nil }
    let nx: Double = min(max(x / width, 0), 1)
    let ny: Double = min(max(1 - y / height, 0), 1)
    return (nx, ny)
}

/// Attach motion + button controllers to `widget` (a top-level window) that
/// forward to ``GTK4PointerTracking``, tagging each update with the window's
/// identity. Called by the window-creating paths on the GTK main thread.
///
/// The controller callbacks are `@convention(c)` (no captured context) and run
/// on the GTK main thread, so they read the `@MainActor`-isolated sink via
/// `MainActor.assumeIsolated` — asserting the known-true main-thread invariant
/// rather than hopping actors from a C callback. Each derives its `windowID`
/// from the widget passed as user-data.
///
/// The function itself is `nonisolated`: it only attaches controllers (it never
/// touches the isolated sink directly) and is called from the backend's
/// window-creation paths, which already run on the GTK main thread. Keeping it
/// unisolated avoids forcing `@MainActor` onto those call sites; the race-prone
/// surface (the handler storage) stays isolated on the enum.
func gtkAttachPointerTracking(to widget: UnsafeMutablePointer<GtkWidget>) {
    // Motion in capture phase so it is observed even while a child control
    // (e.g. a Slider mid-drag) consumes the event in the bubble phase — a global
    // monitor must not go blind during those interactions. The widget rides as
    // user_data so the handler can read the live size and derive the windowID.
    guard let motion = gtk_event_controller_motion_new() else { return }
    gtk_event_controller_set_propagation_phase(motion, GTK_PHASE_CAPTURE)
    g_signal_connect_data(
        gpointer(motion), "motion",
        unsafeBitCast({ (_: OpaquePointer?, x: Double, y: Double, ud: gpointer?) in
            MainActor.assumeIsolated {
                // Bail before any work when nothing is installed.
                guard let onMove = GTK4PointerTracking.onMove, let ud else { return }
                let w: UnsafeMutablePointer<GtkWidget> = ud.assumingMemoryBound(to: GtkWidget.self)
                let width: Double = Double(gtk_widget_get_width(w))
                let height: Double = Double(gtk_widget_get_height(w))
                guard let n = gtkNormalizePointer(x: x, y: y, width: width, height: height) else { return }
                onMove(Int(bitPattern: w), n.x, n.y)
            }
        } as @convention(c) (OpaquePointer?, Double, Double, gpointer?) -> Void,
        to: GCallback.self),
        gpointer(widget), nil,
        GConnectFlags(rawValue: 0)
    )
    gtk_widget_add_controller(widget, motion)

    // Primary-button state via a capture-phase legacy event controller, modelled
    // on GTKFocusState's `gtkTrackPointerPresses`. Capture phase sees raw button
    // events before a child control can claim the sequence (a bubble-phase click
    // gesture misses presses/releases a Button or Slider consumes); watching
    // release AND touch-cancel/grab-broken clears the state even when the grab is
    // lost or a child claims the sequence, so the reported state never sticks at
    // `true`. The handler returns FALSE (0) so events still flow to the UI. The
    // widget rides as user_data so the handler can derive the windowID.
    guard let legacy = gtk_event_controller_legacy_new() else { return }
    gtk_event_controller_set_propagation_phase(legacy, GTK_PHASE_CAPTURE)
    g_signal_connect_data(
        gpointer(legacy), "event",
        unsafeBitCast({ (_: gpointer?, event: OpaquePointer?, ud: gpointer?) -> gboolean in
            MainActor.assumeIsolated {
                guard let onButton = GTK4PointerTracking.onButton, let ud else { return }
                let windowID: Int = Int(bitPattern: ud)
                switch gdk_event_get_event_type(event) {
                case GDK_BUTTON_PRESS:
                    if gdk_button_event_get_button(event) == 1 { onButton(windowID, true) }
                case GDK_BUTTON_RELEASE:
                    if gdk_button_event_get_button(event) == 1 { onButton(windowID, false) }
                case GDK_TOUCH_CANCEL, GDK_GRAB_BROKEN:
                    onButton(windowID, false)
                default:
                    break
                }
            }
            return 0 // let the event through
        } as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> gboolean,
        to: GCallback.self),
        gpointer(widget), nil,
        GConnectFlags(rawValue: 0)
    )
    gtk_widget_add_controller(widget, legacy)
}
