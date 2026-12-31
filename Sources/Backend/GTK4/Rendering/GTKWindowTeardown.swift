import CGTK
import CGTKBridge

// MARK: - A window goes while a popover is open in its sheet (#543)
//
// A Wayland compositor may drop a sheet's window with the window it's
// attached to (GNOME does). A popover still open in the sheet is then a
// protocol error, for which GDK ends the app. So the popovers in a window's
// sheets, covers and dialogs close before it goes. Its own close with it.

/// Close the popovers open in `window`, a sheet, cover or dialog, before the
/// window it was opened from goes. Call it when `window` has been made.
func gtkClosePopoversBeforeParent(of window: UnsafeMutablePointer<GtkWindow>) {
    // The content's `unmap`: the window's own signal comes after its surface
    // went. The content goes on finding its window if it's put in a box there.
    guard let parent = gtk_window_get_transient_for(window), let content = gtk_window_get_child(parent) else { return }
    let object = UnsafeMutableRawPointer(content).assumingMemoryBound(to: GObject.self)
    let key = "swift-closes-popovers"
    guard g_object_get_data(object, key) == nil else { return }
    g_object_set_data(object, key, gpointer(bitPattern: 1))
    let unmapped: @convention(c) (gpointer?, gpointer?) -> Void = { content, _ in
        guard let root = gtk_widget_get_root(content!.assumingMemoryBound(to: GtkWidget.self)) else { return }
        let window = UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)
        guard gtk_widget_get_visible(window) == 0 else { return }
        gtkWindows(openedFrom: windowPointer(window)).forEach(gtkClosePopovers)
    }
    g_signal_connect_data(gpointer(content), "unmap", unsafeBitCast(unmapped, to: GCallback.self),
                          nil, nil, GConnectFlags(rawValue: 0))
}

/// The windows opened from `window`, and from those, the last ones first.
private func gtkWindows(openedFrom window: UnsafeMutablePointer<GtkWindow>) -> [UnsafeMutablePointer<GtkWidget>] {
    let toplevels = gtk_window_get_toplevels()
    var result: [UnsafeMutablePointer<GtkWidget>] = []
    for i in 0..<g_list_model_get_n_items(toplevels) {
        guard let item = g_list_model_get_item(toplevels, i) else { continue }
        defer { g_object_unref(item) }
        let other = item.assumingMemoryBound(to: GtkWindow.self)
        guard gtk_window_get_transient_for(other) == window else { continue }
        result += gtkWindows(openedFrom: other) + [item.assumingMemoryBound(to: GtkWidget.self)]
    }
    return result
}

/// Close what is popped up in `widget`, the innermost first: popovers, menus
/// and the lists of pickers.
private func gtkClosePopovers(in widget: UnsafeMutablePointer<GtkWidget>) {
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        child = gtk_widget_get_next_sibling(c)
        gtkClosePopovers(in: c)
    }
    guard gtk_widget_get_mapped(widget) != 0,
          g_type_check_instance_is_a(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self),
                                     gtk_popover_get_type()) != 0 else { return }
    if let dismissal = GTKPopoverDismissal.of(widget) {
        dismissal.closeWithWindow()
    } else {
        gtk_swift_popover_popdown(widget)
    }
}
