import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - A navigation stack's bar in a cover or popover (#554)
//
// A window shows the header bar of its NavigationStack as its title bar. GTK
// gives a title bar no height in a full-screen window, and a popover has none:
// there, the bar is shown above the content.

/// The box around the content of a cover or popover, with the bar of the
/// navigation stack in it.
final class GTKContentBar {
    typealias Widget = UnsafeMutablePointer<GtkWidget>
    private static let key = "gtk-swift-content-bar"
    private let box: Widget
    private let content: Widget
    private var bar: Widget?

    private init(box: Widget, content: Widget) { (self.box, self.content) = (box, content) }

    /// `content` in a box with its bar.
    static func wrap(_ content: Widget) -> Widget {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        let bar = GTKContentBar(box: box, content: content)
        g_object_set_data_full(gobject(box), key, Unmanaged.passRetained(bar).toOpaque()) {
            Unmanaged<GTKContentBar>.fromOpaque($0!).release()
        }
        gtk_swift_widget_set_layout_manager(box, gtk_swift_custom_layout_new(
            { GTKContentBar.of($0!).map { gtk_widget_get_request_mode($0.content) } ?? GTK_SIZE_REQUEST_CONSTANT_SIZE },
            { widget, orientation, forSize, minimum, natural, minimumBaseline, naturalBaseline in
                minimumBaseline?.pointee = -1
                naturalBaseline?.pointee = -1
                let size: (minimum: gint, natural: gint) = GTKContentBar.of(widget!)?.measure(orientation, forSize) ?? (0, 0)
                minimum?.pointee = size.minimum
                natural?.pointee = size.natural
            },
            { widget, width, height, _ in GTKContentBar.of(widget!)?.allocate(width, height) }))
        gtk_box_append(boxPointer(box), content)
        bar.update()
        return box
    }

    /// `widget` was rebuilt: show the bar of the navigation stack in it in
    /// the cover or popover it is in, else as its window's title bar.
    static func rebuilt(_ widget: Widget) {
        var parent = gtk_widget_get_parent(widget), isInSplitView = false
        while let current = parent {
            if gtkDetail(ofSplitView: current) != nil { isInSplitView = true }
            if let bar = of(current) { return bar.update() }
            // Another popover, on a view in the window.
            if gtkIsPopover(current) { return }
            parent = gtk_widget_get_parent(current)
        }
        // Not cleared if there is none: the stack can be in another part of
        // the window.
        // In a split view, the bar shown can be another column's, or that of
        // a stack around the split view: look in the whole window.
        let root = gtk_widget_get_root(widget).map { widgetFromOpaque($0) }
        let whole = isInSplitView ? root.flatMap { gtk_window_get_child(windowPointer($0)) } : nil
        guard let titlebar = findTitlebar(in: whole ?? widget) else { return }
        // Setting the bar it has would take the focus out of it.
        if let root, gtk_widget_get_parent(titlebar) == root { return }
        gtk_swift_set_root_window_titlebar(widget, titlebar)
    }

    private static func gobject(_ widget: Widget) -> UnsafeMutablePointer<GObject> {
        UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    }

    private static func of(_ widget: Widget) -> GTKContentBar? {
        g_object_get_data(gobject(widget), key).map { Unmanaged<GTKContentBar>.fromOpaque($0).takeUnretainedValue() }
    }

    private func update() {
        let current = findTitlebar(in: content)
        guard current != bar else { return }
        if let bar { gtk_box_remove(boxPointer(box), bar) }
        bar = current
        guard let current else { return }
        // The window's buttons, and dragging or maximizing it by its title
        // bar, are for the window's own.
        gtk_header_bar_set_show_title_buttons(OpaquePointer(current), 0)
        if let handle = gtk_widget_get_first_child(current) {
            let controllers = gtk_widget_observe_controllers(handle)!
            for i in 0..<g_list_model_get_n_items(controllers) {
                guard let controller = g_list_model_get_item(controllers, i) else { continue }
                gtk_event_controller_set_propagation_phase(OpaquePointer(controller), GTK_PHASE_NONE)
                g_object_unref(controller)
            }
            g_object_unref(gpointer(controllers))
        }
        gtk_box_prepend(boxPointer(box), current)
    }

    private func measure(_ orientation: GtkOrientation, _ forSize: gint) -> (minimum: gint, natural: gint) {
        let vertical = orientation == GTK_ORIENTATION_VERTICAL
        var sizes: [(minimum: gint, natural: gint)] = []
        for part in [bar, content] {
            guard let part else { continue }
            var minimum: gint = 0, natural: gint = 0
            gtk_widget_measure(part, orientation, vertical ? forSize : -1, &minimum, &natural, nil, nil)
            sizes.append((minimum, natural))
        }
        return sizes.dropFirst().reduce(sizes[0]) {
            vertical ? ($0.minimum + $1.minimum, $0.natural + $1.natural)
                : (max($0.minimum, $1.minimum), max($0.natural, $1.natural))
        }
    }

    private func allocate(_ width: gint, _ height: gint) {
        var barHeight: gint = 0
        if let bar {
            gtk_widget_measure(bar, GTK_ORIENTATION_VERTICAL, width, nil, &barHeight, nil, nil)
            gtk_swift_allocate_child(bar, 0, 0, width, barHeight, -1)
        }
        gtk_swift_allocate_child(content, 0, barHeight, width, max(0, height - barHeight), -1)
    }
}

func gtkIsPopover(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    g_type_check_instance_is_a(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self),
                               gtk_popover_get_type()) != 0
}
