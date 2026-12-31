import SwiftOpenUI
import CGTK
import CGTKBridge

/// The rows a lazy stack or grid shows: how to find each, and to build it
/// when it scrolls into view.
///
/// With SwiftUI's initializer, a row that is several views is a row for each
/// (docs/proposals/multi-view-bodies.md). That evaluates the bodies of the
/// views it splits, so make this once per render of the container, in the
/// pass of the host around it. A row that is one view isn't built.
struct GTKLazyItems {
    /// Each row's path below the container.
    let paths: [ViewPath]
    /// What `scrollTo` finds each row by.
    let scrollIDs: [AnyHashable?]
    let render: (Int) -> OpaquePointer

    init<Data, Content: View>(_ items: [Data], _ content: @escaping (Data) -> Content) {
        guard let whole = items as? [LazyStackRow] else {
            paths = gtkLazyRowPaths(items)
            scrollIDs = paths.map { if case .element(let id)? = $0.components.last { id } else { nil } }
            render = { index in gtkRenderView(gtkTrackOwnReads { content(items[index]) }) }
            return
        }
        let rows = gtkTrackOwnReads { lazyStackRows(whole, bodies: gtkBody) }
        paths = gtkLazyRowPaths(rows)
        scrollIDs = rows.map(\.scrollID)
        render = { index in gtkRenderView(gtkTrackOwnReads { rows[index].view() }) }
    }
}

/// Lets `scrollTo` find a row of a lazy stack or grid by its id, also one
/// that isn't built.
final class GTKLazyScrollTarget {
    typealias Widget = UnsafeMutablePointer<GtkWidget>
    private static let key = "gtk-swift-lazy-scroll-target"
    private let ids: [AnyHashable?]
    private let scroll: (Widget, Int) -> Void

    private init(ids: [AnyHashable?], scroll: @escaping (Widget, Int) -> Void) {
        self.ids = ids
        self.scroll = scroll
    }

    /// `scroll` brings the row with an index into view.
    static func mark(_ view: Widget, ids: [AnyHashable?], scroll: @escaping (Widget, Int) -> Void) {
        g_object_set_data_full(
            UnsafeMutableRawPointer(view).assumingMemoryBound(to: GObject.self), key,
            Unmanaged.passRetained(GTKLazyScrollTarget(ids: ids, scroll: scroll)).toOpaque(),
            { Unmanaged<GTKLazyScrollTarget>.fromOpaque($0!).release() })
    }

    /// GTK goes by an estimate of where a row is until the rows there are laid
    /// out, and can stop a little short: ask again after that.
    private func scrollExactly(_ view: Widget, _ index: Int) {
        let scroll = { [scroll] (view: Widget) in
            gtkForgetOffsetGiven(to: view)
            scroll(view, index)
        }
        scroll(view)
        let again = Again(scroll: scroll)
        gtk_widget_add_tick_callback(view, { widget, _, data in
            let again = Unmanaged<Again>.fromOpaque(data!).takeUnretainedValue()
            again.frames += 1
            // The first call is before that frame's layout.
            guard again.frames == 2 else { return 1 }
            again.scroll(widget!)
            return 0
        }, Unmanaged.passRetained(again).toOpaque(), { Unmanaged<Again>.fromOpaque($0!).release() })
    }

    private final class Again {
        let scroll: (Widget) -> Void
        var frames = 0
        init(scroll: @escaping (Widget) -> Void) { self.scroll = scroll }
    }

    /// Scroll to the first row with `id` below `root`; false if there is none.
    static func scroll(to id: AnyHashable, in root: Widget) -> Bool {
        if let data = g_object_get_data(UnsafeMutableRawPointer(root).assumingMemoryBound(to: GObject.self), key) {
            let target = Unmanaged<GTKLazyScrollTarget>.fromOpaque(data).takeUnretainedValue()
            if let index = target.ids.firstIndex(of: id) {
                target.scrollExactly(root, index)
                return true
            }
        }
        var child = gtk_widget_get_first_child(root)
        while let current = child {
            if scroll(to: id, in: current) { return true }
            child = gtk_widget_get_next_sibling(current)
        }
        return false
    }
}
