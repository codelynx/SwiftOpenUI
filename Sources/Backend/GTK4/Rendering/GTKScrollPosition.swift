import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation

// MARK: - Scroll position across a parent's rebuilds (#216)
//
// A parent's full rebuild recreates a ScrollView, List or lazy container,
// and the new GtkScrolledWindow started at the top. A scrolling container
// rendered in a pass (a host's, or a lazy row's) now keeps its offsets in
// that pass's `RestorableStateStore`, under an identity it records at its
// own path, written through as it scrolls. So a new identity (another
// `.id`, another branch) is a new container and starts at the top, and the
// offsets go when the container does.

/// A scrolling container's offsets, as last scrolled.
final class GTKScrollMemory {
    var horizontal: Double?
    var vertical: Double?
}

/// The type a scrolling container records its identity with.
private enum GTKScrollMarker {}

/// Keep `scrolled`'s offsets across rebuilds of the pass it is created in.
/// Call it when the container is created, at its path, after its child is
/// set. Outside a pass it does nothing.
func gtkKeepScrollPosition(_ scrolled: UnsafeMutablePointer<GtkWidget>) {
    guard let lifecycle = gtkCurrentPassLifecycle(),
          let identity = lifecycle.recorder.record(GTKScrollMarker.self) else { return }
    let store = lifecycle.restorable
    let memory = store.value(GTKScrollMemory.self, for: identity) ?? GTKScrollMemory()
    store.set(memory, for: identity)
    GTKScrollKeeper(scrolled: scrolled, memory: memory).install()
}

/// Watches one scrolled window: writes its offsets through to the memory,
/// and restores them into a recreated one. Owned by the scrolled window.
final class GTKScrollKeeper {
    let scrolled: UnsafeMutablePointer<GtkWidget>
    let memory: GTKScrollMemory
    /// Restoring an axis: its offset isn't written through until done.
    private var restoringHorizontal = false
    private var restoringVertical = false
    /// The frame clock's "layout" handler while restoring.
    private var clock: gpointer?
    private var layoutHandler: gulong = 0
    /// Layouts since the restore started, and how many in a row the
    /// offsets have held.
    private var layouts = 0
    private var heldLayouts = 0

    init(scrolled: UnsafeMutablePointer<GtkWidget>, memory: GTKScrollMemory) {
        self.scrolled = scrolled
        self.memory = memory
    }

    private var hadjustment: UnsafeMutablePointer<GtkAdjustment>? {
        gtk_scrolled_window_get_hadjustment(OpaquePointer(scrolled))
    }

    private var vadjustment: UnsafeMutablePointer<GtkAdjustment>? {
        gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled))
    }

    private var restoring: Bool { restoringHorizontal || restoringVertical }

    private static let key = "gtk-swift-scroll-keeper"

    static func of(_ scrolled: UnsafeMutablePointer<GtkWidget>) -> GTKScrollKeeper? {
        g_object_get_data(UnsafeMutableRawPointer(scrolled).assumingMemoryBound(to: GObject.self), key)
            .map { Unmanaged<GTKScrollKeeper>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Whether the offsets are still to be put back.
    var isWaitingToRestore: Bool { restoring && heldLayouts == 0 }

    /// Scrolled elsewhere: don't put the offsets back any more.
    func scrolledElsewhere() {
        if restoring { finishRestore() }
    }

    func install() {
        let gobject = UnsafeMutableRawPointer(scrolled).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(gobject, Self.key, Unmanaged.passRetained(self).toOpaque()) {
            Unmanaged<GTKScrollKeeper>.fromOpaque($0!).release()
        }
        let me = Unmanaged.passUnretained(self).toOpaque()
        let onValue: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
            Unmanaged<GTKScrollKeeper>.fromOpaque(userData!).takeUnretainedValue().valueChanged()
        }
        for adjustment in [hadjustment, vadjustment].compactMap({ $0 }) {
            g_signal_connect_data(gpointer(adjustment), "value-changed",
                                  unsafeBitCast(onValue, to: GCallback.self), me, nil, GConnectFlags(rawValue: 0))
        }

        restoringHorizontal = (memory.horizontal ?? 0) > 0
        restoringVertical = (memory.vertical ?? 0) > 0
        guard restoring else { return }
        let onMap: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
            Unmanaged<GTKScrollKeeper>.fromOpaque(userData!).takeUnretainedValue().startRestore()
        }
        let onUnmap: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
            Unmanaged<GTKScrollKeeper>.fromOpaque(userData!).takeUnretainedValue().stopRestore()
        }
        g_signal_connect_data(gpointer(scrolled), "map", unsafeBitCast(onMap, to: GCallback.self),
                              me, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(gpointer(scrolled), "unmap", unsafeBitCast(onUnmap, to: GCallback.self),
                              me, nil, GConnectFlags(rawValue: 0))
    }

    // MARK: Writing through

    private func valueChanged() {
        // A scrolled window being taken down (unmapped) resets its offsets;
        // those aren't the user's.
        guard gtk_widget_get_mapped(scrolled) != 0 else { return }
        if !restoringHorizontal, let h = hadjustment { memory.horizontal = gtk_adjustment_get_value(h) }
        if !restoringVertical, let v = vadjustment { memory.vertical = gtk_adjustment_get_value(v) }
    }

    // MARK: Restoring

    /// Restore after each layout of the window's frame clock, from when the
    /// new container is mapped. Set before its first layout, an offset
    /// doesn't stick: a GtkListView / GtkGridView's first allocation resets
    /// it. Set after a layout, it does, and the frame clock lays out again
    /// in the same frame: the rows a list built at the top are replaced
    /// before the frame is painted, and before the idle that would make
    /// them appear (#198). An axis is done once its offset held through a
    /// few layouts, as an item view re-anchors while it measures the items
    /// it estimated.
    private func startRestore() {
        guard restoring, layoutHandler == 0,
              let frameClock = gtk_widget_get_frame_clock(scrolled) else { return }
        let onLayout: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
            Unmanaged<GTKScrollKeeper>.fromOpaque(userData!).takeUnretainedValue().laidOut()
        }
        clock = gpointer(frameClock)
        g_object_ref(clock)
        layoutHandler = g_signal_connect_data(clock, "layout", unsafeBitCast(onLayout, to: GCallback.self),
                                              Unmanaged.passUnretained(self).toOpaque(), nil,
                                              GConnectFlags(rawValue: 1)) // G_CONNECT_AFTER
        // Make sure a layout comes.
        gtk_widget_queue_allocate(scrolled)
    }

    private func stopRestore() {
        guard layoutHandler != 0, let clock else { return }
        g_signal_handler_disconnect(clock, layoutHandler)
        g_object_unref(clock)
        layoutHandler = 0
        self.clock = nil
    }

    private func laidOut() {
        layouts += 1
        var held = true
        if restoringHorizontal, let h = hadjustment, let target = memory.horizontal {
            held = restore(h, to: target) && held
        }
        if restoringVertical, let v = vadjustment, let target = memory.vertical {
            held = restore(v, to: target) && held
        }
        heldLayouts = held ? heldLayouts + 1 : 0
        if heldLayouts >= 3 {
            finishRestore()
        } else if layouts >= 60 {
            // The range never reached the offset: the content got shorter.
            // Stop at the nearest one.
            for (adjustment, target, restoring) in [
                (hadjustment, memory.horizontal, restoringHorizontal),
                (vadjustment, memory.vertical, restoringVertical),
            ] where restoring {
                guard let adjustment, let target else { continue }
                let limit = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
                gtk_adjustment_set_value(adjustment, min(target, max(0, limit)))
            }
            finishRestore()
        }
    }

    private func finishRestore() {
        restoringHorizontal = false
        restoringVertical = false
        stopRestore()
        valueChanged()
    }

    /// Whether `adjustment` holds `target`. Sets it once the range reaches
    /// it.
    private func restore(_ adjustment: UnsafeMutablePointer<GtkAdjustment>, to target: Double) -> Bool {
        let page = gtk_adjustment_get_page_size(adjustment)
        guard page > 0 else { return false }
        if abs(gtk_adjustment_get_value(adjustment) - target) < 0.01 { return true }
        if gtk_adjustment_get_upper(adjustment) - page >= target - 0.5 {
            gtk_adjustment_set_value(adjustment, target)
        }
        return false
    }
}
