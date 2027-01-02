import CGTK
import CGTKBridge
import SwiftOpenUI

// `.onExitCommand`. An Escape belongs to the innermost one around the focus:
// of several fields, each with its own, only the focused one is left. With the
// focus elsewhere it's the window's Escape shortcut, as before.

private let exitCommandKey = "swiftopenui-exit-command"

func gtkSetExitCommand(_ action: @escaping () -> Void, on widget: UnsafeMutablePointer<GtkWidget>) {
    let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    // One further in, on the same widget, is the one that counts.
    guard g_object_get_data(object, exitCommandKey) == nil else { return }
    g_object_set_data_full(object, exitCommandKey, Unmanaged.passRetained(ClosureBox(action)).toOpaque()) {
        Unmanaged<ClosureBox>.fromOpaque($0!).release()
    }
}

/// Run the exit command around the focus of `window`; false if there is none.
func gtkRunFocusedExitCommand(in window: UnsafeMutablePointer<GtkWidget>) -> Bool {
    var node = gtk_window_get_focus(windowPointer(window))
    while let widget = node {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if let data = g_object_get_data(object, exitCommandKey) {
            Unmanaged<ClosureBox>.fromOpaque(data).takeUnretainedValue().closure()
            return true
        }
        node = gtk_widget_get_parent(widget)
    }
    return false
}
