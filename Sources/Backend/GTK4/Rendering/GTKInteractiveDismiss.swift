import SwiftOpenUI
import CGTK
import CGTKBridge

// MARK: - interactiveDismissDisabled
//
// The modifier marks its content's widget. A sheet or cover looks for the
// first mark in it when the user asks to close it. A popover can't: GTK closes
// one on a click outside without asking, unless its `autohide` is off. So it
// follows the marks, which say when one comes or goes.

extension InteractiveDismissDisabledView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // As LayoutPriorityView: a changed value makes the host rebuild.
        GTK4DescriptorNode(
            kind: .widgetProperty, typeName: "InteractiveDismissDisabledView",
            props: .widgetProperty(GTK4WidgetPropertyDescriptor(value: .interactiveDismissDisabled(isDisabled))),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = gtkRenderView(content)
        // An outer one replaces an inner one's on the same widget.
        GTKInteractiveDismissMark(isDisabled).attach(to: widgetFromOpaque(widget))
        return widget
    }
}

private final class GTKInteractiveDismissMark {
    static let key = "swift-interactive-dismiss"
    let isDisabled: Bool

    init(_ isDisabled: Bool) {
        self.isDisabled = isDisabled
        GTKPopoverDismissal.updateAllSoon()
    }

    deinit { GTKPopoverDismissal.updateAllSoon() }

    func attach(to widget: UnsafeMutablePointer<GtkWidget>) {
        g_object_set_data_full(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self), Self.key,
                               Unmanaged.passRetained(self).toOpaque()) {
            Unmanaged<GTKInteractiveDismissMark>.fromOpaque($0!).release()
        }
    }
}

/// Whether the user can't close the sheet, cover or popover that shows
/// `content`, as it is now. The first modifier in it decides.
func gtkInteractiveDismissDisabled(in content: UnsafeMutablePointer<GtkWidget>?) -> Bool {
    content.flatMap { gtkFirstData(GTKInteractiveDismissMark.key, in: $0) }
        .map { Unmanaged<GTKInteractiveDismissMark>.fromOpaque($0).takeUnretainedValue().isDisabled } ?? false
}

/// The data under `key` of the first widget in `widget` that has it,
/// outermost first. Not in a popover on a widget there: that is a
/// presentation of its own.
func gtkFirstData(_ key: String, in widget: UnsafeMutablePointer<GtkWidget>) -> gpointer? {
    if let data = g_object_get_data(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self), key) {
        return data
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if g_type_check_instance_is_a(UnsafeMutableRawPointer(c).assumingMemoryBound(to: GTypeInstance.self),
                                      gtk_popover_get_type()) == 0, let found = gtkFirstData(key, in: c) {
            return found
        }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}

/// Lets the user close a popover, or not, by what its content says now.
/// Held by the popover.
final class GTKPopoverDismissal {
    typealias Widget = UnsafeMutablePointer<GtkWidget>
    private static let key = "swift-popover-dismissal"
    nonisolated(unsafe) private static var all: [ObjectIdentifier: () -> GTKPopoverDismissal?] = [:]
    nonisolated(unsafe) private static var isUpdateScheduled = false

    private let popover: Widget
    private weak var state: GTKPresentationState?
    /// Where a `.cancelAction` button in the popover is registered.
    private let shortcutScope: Int

    private init(_ popover: Widget, state: GTKPresentationState, shortcutScope: Int) {
        self.popover = popover
        self.state = state
        self.shortcutScope = shortcutScope
    }

    deinit { Self.all[ObjectIdentifier(self)] = nil }

    static func attach(to popover: Widget, state: GTKPresentationState, shortcutScope: Int) {
        let dismissal = GTKPopoverDismissal(popover, state: state, shortcutScope: shortcutScope)
        all[ObjectIdentifier(dismissal)] = { [weak dismissal] in dismissal }
        let data = Unmanaged.passRetained(dismissal).toOpaque()
        g_object_set_data_full(UnsafeMutableRawPointer(popover).assumingMemoryBound(to: GObject.self), key, data) {
            Unmanaged<GTKPopoverDismissal>.fromOpaque($0!).release()
        }
        // Runs before GTK's own, which closes the popover on Escape.
        let keys = gtk_event_controller_key_new()!
        let pressed: @convention(c) (OpaquePointer?, guint, guint, guint, gpointer?) -> gboolean = { _, keyval, _, state, data in
            Unmanaged<GTKPopoverDismissal>.fromOpaque(data!).takeUnretainedValue().pressed(keyval, state) ? 1 : 0
        }
        g_signal_connect_data(gpointer(keys), "key-pressed", unsafeBitCast(pressed, to: GCallback.self),
                              data, nil, GConnectFlags(rawValue: 0))
        gtk_widget_add_controller(popover, keys)
    }

    static func of(_ popover: Widget) -> GTKPopoverDismissal? {
        g_object_get_data(UnsafeMutableRawPointer(popover).assumingMemoryBound(to: GObject.self), key)
            .map { Unmanaged<GTKPopoverDismissal>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Update the open popovers, from the main loop: a mark comes or goes
    /// while its content is being built or destroyed.
    static func updateAllSoon() {
        guard !isUpdateScheduled, !all.isEmpty else { return }
        isUpdateScheduled = true
        g_idle_add_full(G_PRIORITY_HIGH_IDLE, { _ -> gboolean in
            GTKPopoverDismissal.isUpdateScheduled = false
            GTKPopoverDismissal.all.values.compactMap { $0() }.forEach { $0.update() }
            return 0 // G_SOURCE_REMOVE
        }, nil, nil)
    }

    private var gtkPopover: UnsafeMutablePointer<GtkPopover> {
        UnsafeMutableRawPointer(popover).assumingMemoryBound(to: GtkPopover.self)
    }

    private var isDisabled: Bool { gtkInteractiveDismissDisabled(in: gtk_popover_get_child(gtkPopover)) }

    func update() {
        let autohide: gboolean = isDisabled ? 0 : 1
        guard gtk_popover_get_autohide(gtkPopover) != autohide else { return }
        guard gtk_widget_get_visible(popover) != 0 else {
            gtk_popover_set_autohide(gtkPopover, autohide)
            return
        }
        // GTK applies it when it shows the popover: show it again, with its
        // focus. That isn't the user closing it.
        let focus = focusInside.map { widget -> GTKWeakWidget in
            let weak = GTKWeakWidget()
            weak.set(widget)
            return weak
        }
        state?.movingPopover = true
        gtk_widget_set_visible(popover, 0)
        gtk_popover_set_autohide(gtkPopover, autohide)
        gtk_popover_popup(gtkPopover)
        state?.movingPopover = false
        if focus?.with({ gtk_widget_grab_focus($0) != 0 }) != true { focusContent() }
    }

    /// Its window is going. The app's `isPresented` isn't changed, as when
    /// any presenting view goes.
    func closeWithWindow() {
        state?.movingPopover = true
        gtk_swift_popover_popdown(popover)
        state?.movingPopover = false
    }

    /// GTK gives the focus to a popover it shows only if its autohide is on.
    /// Keys go to this one too, not to what is behind it.
    func focusContent() {
        guard gtk_popover_get_autohide(gtkPopover) == 0, focusInside == nil,
              gtk_widget_child_focus(popover, GTK_DIR_TAB_FORWARD) == 0 else { return }
        gtk_widget_set_focusable(popover, 1)
        gtk_widget_grab_focus(popover)
    }

    private var focusInside: Widget? {
        guard let root = gtk_widget_get_root(popover), let focus = gtk_root_get_focus(root),
              focus == popover || gtk_widget_is_ancestor(focus, popover) != 0 else { return nil }
        return focus
    }

    private func pressed(_ keyval: guint, _ state: guint) -> Bool {
        guard gtkIsEscape(keyval, state), isDisabled else { return false }
        _ = KeyboardShortcutRegistry.shared.dispatch(.cancelAction, windowID: shortcutScope)
        return true
    }
}
