import CGTK
import CGTKBridge

// MARK: - What is open follows the tab or page of its presenting view
//
// A TabView renders all its tabs, and a navigation stack keeps its covered
// pages, so a view that isn't shown can set `isPresented`. As measured in
// SwiftUI on macOS 27.3.1, for a hidden tab and a covered page alike:
// - What is asked for meanwhile waits, and opens when the page is shown.
// - Leaving the page closes a sheet, running `onDismiss`; `isPresented` stays
//   true, and the sheet opens again, with new state, when the page is shown.
// - Leaving it dismisses an alert, a confirmation dialog or a popover:
//   `isPresented` becomes false, and no button's action runs.
// GTK does the popover's part. Covers don't follow: macOS has none to measure.

private let gtkShowsOnePageKey = "gtk-swift-shows-one-page"

/// `stack` shows one of its children, a TabView's tabs or the pages of a
/// navigation stack: what they have open follows it.
func gtkFollowShownPage(_ stack: UnsafeMutablePointer<GtkWidget>) {
    g_object_set_data(UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self), gtkShowsOnePageKey,
                      gpointer(bitPattern: 1))
    let onChange: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, _ in
        GTKPresentationsOnPages.shared.updateSoon()
    }
    g_signal_connect_data(gpointer(stack), "notify::visible-child", unsafeBitCast(onChange, to: GCallback.self),
                          nil, nil, GConnectFlags(rawValue: 0))
}

/// A view's widget, not held: a rebuild can make another. For a presenting view,
/// not its anchor, which can be the container the tabs or pages are in.
final class GTKWeakWidget {
    private let ref = UnsafeMutablePointer<GWeakRef>.allocate(capacity: 1)

    init() { g_weak_ref_init(ref, nil) }

    deinit {
        g_weak_ref_clear(ref)
        ref.deallocate()
    }

    func set(_ widget: UnsafeMutablePointer<GtkWidget>) { g_weak_ref_set(ref, gpointer(widget)) }

    /// Run `body` with the widget; nil if it's gone.
    func with<T>(_ body: (UnsafeMutablePointer<GtkWidget>) -> T?) -> T? {
        guard let object = g_weak_ref_get(ref) else { return nil }
        defer { g_object_unref(object) }
        return body(object.assumingMemoryBound(to: GtkWidget.self))
    }

    /// The window it is in.
    var root: UnsafeMutablePointer<GtkWindow>? {
        with { gtk_widget_get_root($0).map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWindow.self) } }
    }

    /// Whether it is in a tab or on a page that isn't the shown one; nil if
    /// it isn't in a window.
    var isHidden: Bool? {
        with { widget in
            guard gtk_widget_get_root(widget) != nil else { return nil }
            var page = widget
            while let parent = gtk_widget_get_parent(page) {
                let object = UnsafeMutableRawPointer(parent).assumingMemoryBound(to: GObject.self)
                if g_object_get_data(object, gtkShowsOnePageKey) != nil,
                   gtk_stack_get_visible_child(OpaquePointer(parent)) != page {
                    return true
                }
                page = parent
            }
            return false
        }
    }
}

/// The sheets, alerts and dialogs that are open or waiting for their page.
final class GTKPresentationsOnPages {
    nonisolated(unsafe) static let shared = GTKPresentationsOnPages()

    private struct Entry { weak var presentation: GTKPresentationState? }
    private var entries: [Entry] = []
    private var isScheduled = false

    func add(_ presentation: GTKPresentationState) {
        entries.removeAll { $0.presentation == nil || $0.presentation === presentation }
        entries.append(Entry(presentation: presentation))
    }

    /// From the main loop: a rebuild may be making the stack again.
    func updateSoon() {
        guard !isScheduled, entries.contains(where: { $0.presentation != nil }) else { return }
        isScheduled = true
        g_idle_add({ _ -> gboolean in
            let shared = GTKPresentationsOnPages.shared
            shared.isScheduled = false
            for entry in shared.entries { entry.presentation?.followPage() }
            return 0 // G_SOURCE_REMOVE
        }, nil)
    }
}

extension GTKPresentationState {
    /// The presenting view was rendered: `widget` is its widget now.
    func rendered(_ widget: UnsafeMutablePointer<GtkWidget>) {
        presenterWidget.set(widget)
        if waiting != nil { GTKPresentationsOnPages.shared.updateSoon() }
    }

    /// Call `open` with the window to open it from: now, or once the page of
    /// the presenting view is shown. False if neither that view nor `anchor`
    /// is in a window.
    func openWhenShown(from anchor: UnsafeMutablePointer<GtkWidget>,
                       _ open: @escaping (UnsafeMutablePointer<GtkWindow>) -> Void) -> Bool {
        let anchorRoot = gtk_widget_get_root(anchor).map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWindow.self) }
        guard let root = presenterWidget.root ?? anchorRoot else { return false }
        GTKPresentationsOnPages.shared.add(self)
        if presenterWidget.isHidden == true { openOnceShown(open) } else { open(root) }
        return true
    }

    func openOnceShown(_ open: @escaping (UnsafeMutablePointer<GtkWindow>) -> Void) {
        waiting = { [weak self] in self?.presenterWidget.root.map(open) }
    }

    /// Another page is shown, or the presenting view has a new widget.
    fileprivate func followPage() {
        guard let isHidden = presenterWidget.isHidden else { return }
        if let present = waiting {
            guard !isHidden else { return }
            waiting = nil
            present()
        } else if isHidden {
            if let sheet = g_object_get_data(object, "swift-sheet-active"),
               g_object_get_data(object, "swift-sheet-window") != nil {
                // Its window holds it.
                Unmanaged<SheetInfo>.fromOpaque(sheet).takeUnretainedValue().closeUntilShown()
            }
            for key in ["swift-alert-window", "swift-dialog-window"] {
                // As closed by the user: sets `isPresented`.
                g_object_get_data(object, key).map { gtk_window_close($0.assumingMemoryBound(to: GtkWindow.self)) }
            }
        }
    }
}
