import SwiftOpenUI
import CGTK
import CGTKBridge

// @FocusState changes reach the view (#276), as in SwiftUI: a focus change
// from code or from the user (a click, Tab, a widget taking focus) rebuilds
// the view that shows it.

// MARK: - Focus loss during a rebuild

/// Nonzero while a host removes its old content during a rebuild.
///
/// The focused widget's "leave" isn't a real focus loss when the rebuild
/// puts focus back on its replacement, and acting on it before the new body
/// is built would show no focus. Where GTK sends it while the widget is
/// removed, the loss is held until the body is built, then applied just
/// before the rebuild restores focus: a restored widget's "enter" sets the
/// state again, and a widget that is gone stays lost. (GTK 4.22 sends it
/// later, when restore moves focus, which the settle step below covers.)
private var gtkRebuildTeardownDepth = 0
private var gtkHeldFocusLosses: [() -> Void] = []

/// Runs `body` (removing a host's old content) with focus losses held.
func gtkWithFocusLossesHeld(_ body: () -> Void) {
    gtkRebuildTeardownDepth += 1
    defer { gtkRebuildTeardownDepth -= 1 }
    body()
}

/// Applies the losses held during a rebuild. Call after the new body is
/// built and before focus is restored.
func gtkApplyHeldFocusLosses() {
    guard gtkRebuildTeardownDepth == 0, !gtkHeldFocusLosses.isEmpty else { return }
    let losses = gtkHeldFocusLosses
    gtkHeldFocusLosses = []
    for loss in losses { loss() }
}

/// A focus controller's "leave": applied now, or held if a rebuild is
/// removing the widget.
func gtkFocusLoss(_ loss: @escaping () -> Void) {
    if gtkRebuildTeardownDepth > 0 {
        gtkHeldFocusLosses.append(loss)
    } else {
        loss()
    }
}

// MARK: - Focus events update the view

/// Nonzero while a rebuild applies held losses and restores focus. Focus
/// events in that window are the rebuild's own: they rebuild again only if
/// they leave a storage with a different value than before.
private var gtkFocusSettleDepth = 0
private var gtkFocusSettleChecks: [ObjectIdentifier: () -> Void] = [:]

/// Runs `body` (applying held losses, restoring focus) as one settle step.
func gtkSettlingFocus(_ body: () -> Void) {
    gtkFocusSettleDepth += 1
    body()
    gtkFocusSettleDepth -= 1
    guard gtkFocusSettleDepth == 0, !gtkFocusSettleChecks.isEmpty else { return }
    let checks = gtkFocusSettleChecks
    gtkFocusSettleChecks = [:]
    for check in checks.values { check() }
}

/// Store a focus change from a platform event; rebuild the host that owns
/// the state if the value changed, so the view shows it.
func gtkApplyFocusEvent<Value>(_ storage: FocusStateStorage<Value>, _ newValue: Value?) {
    let before = storage.value
    storage.setValue(newValue)
    guard storage.value != before else { return }
    if gtkFocusSettleDepth > 0 {
        let id = ObjectIdentifier(storage)
        if gtkFocusSettleChecks[id] == nil {
            // A full rebuild: the rebuild settling now records its
            // descriptor after this change, but its widgets show the value
            // before it, so the narrow path would find nothing to update.
            gtkFocusSettleChecks[id] = {
                if storage.value != before { gtkRebuildForFocusEvent(storage.host, full: true) }
            }
        }
        return
    }
    gtkRebuildForFocusEvent(storage.host)
}

// MARK: - A pointer press isn't cut short

/// Whether a pointer button (or touch) is pressed in a window that has a
/// focus-bound widget. Kept by a capture-phase controller on the window,
/// which sees the press before any widget does. (GDK's device modifier
/// state can't stand in: while the press that moves focus is handled, it
/// still holds the state from before the press.)
var gtkPointerPressed = false

/// Hosts waiting for the pointer release before they rebuild.
private var gtkHostsWaitingForPointerRelease: [GTKViewHost] = []

/// The press ended (release, touch end, or a broken grab). The waiting
/// hosts rebuild from an idle callback, after the widgets have handled the
/// release (a button its click).
func gtkPointerReleased() {
    gtkPointerPressed = false
    gtkRunHeldRebuilds()
}

/// Have `host` rebuild only once the press ends.
func gtkHoldRebuild(of host: GTKViewHost) {
    guard !gtkHostsWaitingForPointerRelease.contains(where: { $0 === host }) else { return }
    host.beginInteractiveUpdate()
    gtkHostsWaitingForPointerRelease.append(host)
}

func gtkRunHeldRebuilds() {
    guard !gtkHostsWaitingForPointerRelease.isEmpty else { return }
    g_idle_add({ _ -> gboolean in
        guard !gtkPointerPressed else { return 0 }
        let hosts = gtkHostsWaitingForPointerRelease
        gtkHostsWaitingForPointerRelease = []
        hosts.forEach { $0.endInteractiveUpdate() }
        return 0 // G_SOURCE_REMOVE
    }, nil)
}

private let gtkPressTrackerKey = "gtk-swift-focus-press-tracker"

/// Track pointer presses in the window that will hold `widget`, once it is
/// mapped (before the user can press anything in it). One tracker per window.
func gtkTrackPointerPresses(for widget: UnsafeMutablePointer<GtkWidget>) {
    g_signal_connect_data(
        gpointer(widget), "map",
        unsafeBitCast({ (w: gpointer?, _: gpointer?) in
            guard let w, let root = gtk_widget_get_root(widgetFromOpaque(OpaquePointer(w))) else { return }
            let rootWidget = UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)
            let object = UnsafeMutableRawPointer(rootWidget).assumingMemoryBound(to: GObject.self)
            guard g_object_get_data(object, gtkPressTrackerKey) == nil else { return }
            g_object_set_data(object, gtkPressTrackerKey, UnsafeMutableRawPointer(bitPattern: 1))
            let legacy = gtk_event_controller_legacy_new()!
            gtk_event_controller_set_propagation_phase(legacy, GTK_PHASE_CAPTURE)
            g_signal_connect_data(
                gpointer(legacy), "event",
                unsafeBitCast({ (_: gpointer?, event: OpaquePointer?, _: gpointer?) -> gboolean in
                    switch gdk_event_get_event_type(event) {
                    case GDK_BUTTON_PRESS, GDK_TOUCH_BEGIN:
                        gtkPointerPressed = true
                    case GDK_BUTTON_RELEASE, GDK_TOUCH_END, GDK_TOUCH_CANCEL, GDK_GRAB_BROKEN:
                        if gtkPointerPressed { gtkPointerReleased() }
                    default:
                        break
                    }
                    return 0 // let the event through
                } as @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> gboolean, to: GCallback.self),
                nil, nil, GConnectFlags(rawValue: 0))
            gtk_widget_add_controller(rootWidget, legacy)
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
}

/// Rebuild `host` for a focus event. A press that moved focus (onto a
/// button, into a field) is still in progress: a full rebuild now would
/// destroy the pressed widget before the release, and a button would lose
/// its click. So while the pointer is pressed the host treats it as an
/// interaction (the narrow text/color path still applies at once), and a
/// full rebuild runs once the press ends.
private func gtkRebuildForFocusEvent(_ anyHost: AnyViewHost?, full: Bool = false) {
    func schedule(_ anyHost: AnyViewHost?) {
        if full, let host = anyHost as? GTKViewHost {
            host.scheduleFullRebuild()
        } else {
            anyHost?.scheduleRebuild()
        }
    }
    guard let host = anyHost as? GTKViewHost, gtkPointerPressed else {
        schedule(anyHost)
        return
    }
    gtkHoldRebuild(of: host)
    schedule(host)
}

// MARK: - Focus set from code moves native focus

/// Whether `widget` or one of its descendants (an entry's GtkText) has focus.
func gtkWidgetContainsFocus(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    guard gtk_swift_is_widget(widget) != 0,
          let root = gtk_widget_get_root(widget),
          let focus = gtk_root_get_focus(root) else { return false }
    return focus == widget || gtk_widget_is_ancestor(focus, widget) != 0
}

/// Register `callback` for focus set from code on `storage`, keyed by
/// `widget` and removed when the widget is destroyed, so each rendered
/// field answers for itself and a rebuild doesn't pile up stale handlers.
func gtkAddFocusCallback<Value>(_ storage: FocusStateStorage<Value>,
                                for widget: UnsafeMutablePointer<GtkWidget>,
                                _ callback: @escaping (Value?) -> Void) {
    let key = AnyHashable(UInt(bitPattern: widget))
    storage.addPlatformFocusCallback(key: key, callback)
    let removeBox = Unmanaged.passRetained(ClosureBox { [weak storage] in
        storage?.removePlatformFocusCallback(key: key)
    }).toOpaque()
    g_signal_connect_data(
        gpointer(widget), "destroy",
        unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
            Unmanaged<ClosureBox>.fromOpaque(ud!).takeUnretainedValue().closure()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
        removeBox,
        { (ud: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
            Unmanaged<ClosureBox>.fromOpaque(ud!).release()
        }, GConnectFlags(rawValue: 0))
}
