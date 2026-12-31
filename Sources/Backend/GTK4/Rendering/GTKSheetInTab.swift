import CGTK
import CGTKBridge

// MARK: - Sheets and the tab their presenting view is in
//
// A TabView renders all its tabs, and a view in one that isn't shown can set
// `isPresented`. As measured in SwiftUI on macOS 27.3.1, its sheet waits and
// opens when the tab is shown, and leaving the tab closes it; `isPresented`
// stays true. Closing it so runs `onDismiss`, as when the presenting view
// goes, and it opens again with the tab: a choice, not measured.

private let gtkTabStackKey = "gtk-swift-tab-stack"

/// `stack` shows a TabView's tabs: sheets presented from them follow it.
func gtkFollowShownTab(_ stack: UnsafeMutablePointer<GtkWidget>) {
    // The mark is only tested for, never followed.
    g_object_set_data(UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self), gtkTabStackKey, gpointer(stack))
    let onChange: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, _ in
        GTKSheetsInTabs.shared.updateSoon()
    }
    g_signal_connect_data(gpointer(stack), "notify::visible-child", unsafeBitCast(onChange, to: GCallback.self),
                          nil, nil, GConnectFlags(rawValue: 0))
}

/// Whether `widget` is in a tab that isn't the shown one.
private func gtkIsInHiddenTab(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    var page = widget
    while let parent = gtk_widget_get_parent(page) {
        if g_object_get_data(UnsafeMutableRawPointer(parent).assumingMemoryBound(to: GObject.self), gtkTabStackKey) != nil,
           gtk_stack_get_visible_child(OpaquePointer(parent)) != page {
            return true
        }
        page = parent
    }
    return false
}

/// The widget of a view that presents a sheet, not held: a rebuild can make
/// another. Not the anchor, which can be the container the tabs are in.
final class GTKPresenterWidget {
    private let ref = UnsafeMutablePointer<GWeakRef>.allocate(capacity: 1)

    init() { g_weak_ref_init(ref, nil) }

    deinit {
        g_weak_ref_clear(ref)
        ref.deallocate()
    }

    func set(_ widget: UnsafeMutablePointer<GtkWidget>) { g_weak_ref_set(ref, gpointer(widget)) }

    /// Whether it is in a hidden tab; nil if it isn't in a window.
    var isInHiddenTab: Bool? {
        guard let object = g_weak_ref_get(ref) else { return nil }
        defer { g_object_unref(object) }
        let widget = object.assumingMemoryBound(to: GtkWidget.self)
        return gtk_widget_get_root(widget) == nil ? nil : gtkIsInHiddenTab(widget)
    }

    var root: UnsafeMutablePointer<GtkWindow>? {
        guard let object = g_weak_ref_get(ref) else { return nil }
        defer { g_object_unref(object) }
        return gtk_widget_get_root(object.assumingMemoryBound(to: GtkWidget.self))
            .map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWindow.self) }
    }
}

/// The sheets that are open or waiting for their tab.
final class GTKSheetsInTabs {
    nonisolated(unsafe) static let shared = GTKSheetsInTabs()

    private struct Entry { weak var sheet: SheetInfo? }
    private var entries: [Entry] = []
    private var isScheduled = false

    func add(_ sheet: SheetInfo) {
        entries.removeAll { $0.sheet == nil }
        entries.append(Entry(sheet: sheet))
    }

    /// From the main loop: a rebuild may be making the tabs again.
    func updateSoon() {
        guard !isScheduled, entries.contains(where: { $0.sheet != nil }) else { return }
        isScheduled = true
        g_idle_add({ _ -> gboolean in
            let sheets = GTKSheetsInTabs.shared
            sheets.isScheduled = false
            for entry in sheets.entries { entry.sheet?.followTab() }
            return 0 // G_SOURCE_REMOVE
        }, nil)
    }
}
