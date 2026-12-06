import CGTK
import CGTKBridge

// MARK: - IME composition across rebuilds (#249)
//
// A full rebuild destroys and recreates every text input, which would throw
// away text being composed (Japanese/Chinese input, dead keys). The rule,
// as in SwiftUI: a rebuild keeps the composition. While a text input is
// composing, its containing hosts treat it as an interaction: in-place
// (narrow path) updates still apply, and a full rebuild waits until the
// composition ends (committed, cancelled, focus lost, or the widget
// destroyed), then runs once. Win32 does the same (Win32IMEComposition).

/// The composition state of one GtkText or GtkTextView.
final class GTKIMECompositionGuard {
    /// The hosts the current composition was begun on; empty when idle.
    private(set) var hosts: [GTKViewHost] = []
    private(set) var isComposing = false

    /// Any number of starts make one composition.
    func begin(_ widget: UnsafeMutablePointer<GtkWidget>) {
        guard !isComposing else { return }
        isComposing = true
        hosts = GTKViewHost.containingHosts(of: widget)
        hosts.forEach { $0.beginInteractiveUpdate() }
    }

    /// End the composition on exactly the hosts it was begun on.
    func end() {
        guard isComposing else { return }
        isComposing = false
        let begun = hosts
        hosts = []
        begun.forEach { $0.endInteractiveUpdate() }
    }

    /// Non-empty preedit text is a composition; empty ends it.
    func preeditChanged(_ widget: UnsafeMutablePointer<GtkWidget>, preedit: String) {
        if preedit.isEmpty { end() } else { begin(widget) }
    }
}

private let gtkIMEGuardKey = "gtk-swift-ime-guard"

/// Install the composition guard on a text input: `widget` is a GtkEntry,
/// GtkPasswordEntry or GtkSearchEntry (the guard goes on its GtkText
/// delegate, which owns the input method) or a GtkTextView.
func gtkInstallIMECompositionGuard(on widget: UnsafeMutablePointer<GtkWidget>) {
    guard let target = gtkIMETarget(of: widget),
          gtkIMECompositionGuard(of: target) == nil else { return }
    let guardState = GTKIMECompositionGuard()
    let ptr = Unmanaged.passRetained(guardState).toOpaque()
    let gobject = UnsafeMutableRawPointer(target).assumingMemoryBound(to: GObject.self)
    // Owned by the widget; released (ending any composition) at finalize.
    g_object_set_data_full(gobject, gtkIMEGuardKey, ptr) { data in
        let state = Unmanaged<GTKIMECompositionGuard>.fromOpaque(data!)
        state.takeUnretainedValue().end()
        state.release()
    }

    let preeditChanged: @convention(c) (gpointer?, UnsafePointer<CChar>?, gpointer?) -> Void = { widget, preedit, data in
        guard let widget, let data else { return }
        Unmanaged<GTKIMECompositionGuard>.fromOpaque(data).takeUnretainedValue()
            .preeditChanged(widget.assumingMemoryBound(to: GtkWidget.self),
                            preedit: preedit.map { String(cString: $0) } ?? "")
    }
    g_signal_connect_data(gpointer(target), "preedit-changed",
                          unsafeBitCast(preeditChanged, to: GCallback.self),
                          ptr, nil, GConnectFlags(rawValue: 0))

    // Destroyed while composing (a parent rebuild, a closed window).
    let ended: @convention(c) (gpointer?, gpointer?) -> Void = { _, data in
        guard let data else { return }
        Unmanaged<GTKIMECompositionGuard>.fromOpaque(data).takeUnretainedValue().end()
    }
    g_signal_connect_data(gpointer(target), "destroy",
                          unsafeBitCast(ended, to: GCallback.self),
                          ptr, nil, GConnectFlags(rawValue: 0))

    // Focus lost: the input method commits or drops the preedit.
    let focus = gtk_event_controller_focus_new()!
    g_signal_connect_data(gpointer(focus), "leave",
                          unsafeBitCast(ended, to: GCallback.self),
                          ptr, nil, GConnectFlags(rawValue: 0))
    gtk_widget_add_controller(target, focus)
}

/// The widget that owns the input method: an entry's GtkText delegate, or
/// the widget itself.
private func gtkIMETarget(of widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
    guard gtk_swift_is_widget(widget) != 0 else { return nil }
    if gtk_swift_widget_is_editable(widget) != 0,
       let delegate = gtk_editable_get_delegate(OpaquePointer(widget)) {
        return UnsafeMutableRawPointer(delegate).assumingMemoryBound(to: GtkWidget.self)
    }
    return widget
}

/// The guard on `widget` (or its GtkText delegate), if it has one.
func gtkIMECompositionGuard(of widget: UnsafeMutablePointer<GtkWidget>) -> GTKIMECompositionGuard? {
    guard let target = gtkIMETarget(of: widget) else { return nil }
    let gobject = UnsafeMutableRawPointer(target).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, gtkIMEGuardKey) else { return nil }
    return Unmanaged<GTKIMECompositionGuard>.fromOpaque(raw).takeUnretainedValue()
}

/// Whether `widget` is a text input with a composition in progress.
func gtkIsComposing(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    gtkIMECompositionGuard(of: widget)?.isComposing ?? false
}
