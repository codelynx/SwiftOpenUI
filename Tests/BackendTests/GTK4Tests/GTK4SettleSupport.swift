import Foundation
import CGTK
import CGTKBridge
@testable import BackendGTK4

/// Runs the main loop for `seconds`, then on until the windows have caught
/// up: nothing left to run (rebuilds and `onAppear` are idle callbacks), and
/// each window has drawn a frame since, which lays it out. Twice, as a frame
/// can queue more work, such as a popover's new size.
///
/// A fixed wait alone is too short on a slow machine. Wayland doesn't draw a
/// covered window: that is given up on after 200 polls with nothing to do
/// (0.1 seconds or more, longer the slower the machine), and windows that
/// never stop changing after 5 seconds.
func settleWindows(atLeast seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if g_main_context_iteration(nil, 0) == 0 { usleep(500) } }

    let limit = Date().addingTimeInterval(5)
    func runPending() {
        while g_main_context_pending(nil) != 0, Date() < limit { g_main_context_iteration(nil, 0) }
    }
    runPending()
    for _ in 0..<2 {
        let drawn = frameCounts()
        for clock in drawn.keys { gdk_frame_clock_request_phase(clock, GDK_FRAME_CLOCK_PHASE_PAINT) }
        var idlePolls = 0
        // A window closed meanwhile is no longer in `frameCounts`.
        while idlePolls < 200, Date() < limit, frameCounts().contains(where: { $0.value == drawn[$0.key] }) {
            if g_main_context_iteration(nil, 0) == 0 { idlePolls += 1; usleep(500) }
        }
        runPending()
    }
}

/// How many frames each mapped window has drawn, by its frame clock.
private func frameCounts() -> [OpaquePointer: gint64] {
    let windows = gtk_window_get_toplevels()!
    var counts: [OpaquePointer: gint64] = [:]
    for i in 0..<g_list_model_get_n_items(windows) {
        guard let raw = g_list_model_get_item(windows, i) else { continue }
        defer { g_object_unref(raw) }
        let window = raw.assumingMemoryBound(to: GtkWidget.self)
        guard gtk_widget_get_mapped(window) != 0, let clock = gtk_widget_get_frame_clock(window) else { continue }
        counts[clock] = gdk_frame_clock_get_frame_counter(clock)
    }
    return counts
}

/// Put `content` in `window` as an app's window has it: with the title bar of
/// a navigation stack in it. GTK warns when a window on screen gets its first
/// one, as it did when the stack was rebuilt.
func setContent(_ content: UnsafeMutablePointer<GtkWidget>, of window: UnsafeMutablePointer<GtkWidget>) {
    if let titlebar = findTitlebar(in: content) { gtk_window_set_titlebar(windowPointer(window), titlebar) }
    gtk_window_set_child(windowPointer(window), content)
}
