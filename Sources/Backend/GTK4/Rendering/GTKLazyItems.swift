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
    let scrollIDs: [[AnyHashable]]
    let render: (Int) -> OpaquePointer

    init<Data, Content: View>(_ items: [Data], _ content: @escaping (Data) -> Content) {
        guard let whole = items as? [LazyStackRow] else {
            paths = gtkLazyRowPaths(items)
            scrollIDs = paths.map { if case .element(let id)? = $0.components.last { [id] } else { [] } }
            render = { index in gtkRenderView(gtkTrackOwnReads { content(items[index]) }) }
            return
        }
        let rows = gtkTrackOwnReads { lazyStackRows(whole, bodies: gtkBody) }
        paths = gtkLazyRowPaths(rows)
        scrollIDs = rows.map { [$0.scrollID] }
        render = { index in gtkRenderView(gtkTrackOwnReads { rows[index].view() }) }
    }
}

/// Lets `scrollTo` find a row of a lazy stack or grid by its id, also one
/// that isn't built.
final class GTKLazyScrollTarget {
    typealias Widget = UnsafeMutablePointer<GtkWidget>
    private static let key = "gtk-swift-lazy-scroll-target"
    private let ids: [[AnyHashable]]
    private let scroll: (Widget, Int) -> Void
    /// The rows of a `List` have padding, which is part of them.
    private let isList: Bool

    private init(ids: [[AnyHashable]], isList: Bool, scroll: @escaping (Widget, Int) -> Void) {
        self.ids = ids
        self.isList = isList
        self.scroll = scroll
    }

    /// `scroll` brings the row with an index into view.
    static func mark(_ view: Widget, ids: [[AnyHashable]], isList: Bool = false, scroll: @escaping (Widget, Int) -> Void) {
        g_object_set_data_full(
            UnsafeMutableRawPointer(view).assumingMemoryBound(to: GObject.self), key,
            Unmanaged.passRetained(GTKLazyScrollTarget(ids: ids, isList: isList, scroll: scroll)).toOpaque(),
            { Unmanaged<GTKLazyScrollTarget>.fromOpaque($0!).release() })
    }

    /// GTK scrolls in its next layout.
    func scroll(_ view: Widget, to index: Int) {
        gtkForgetOffsetGiven(to: view)
        scroll(view, index)
    }

    static func of(_ widget: Widget) -> GTKLazyScrollTarget? {
        g_object_get_data(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self), key)
            .map { Unmanaged<GTKLazyScrollTarget>.fromOpaque($0).takeUnretainedValue() }
    }

    private static let indexKey = "gtk-swift-lazy-row-index"

    /// `cell`, the child of a list item, shows the row `index` now; nil: none.
    static func setRow(_ index: Int?, of cell: Widget) {
        g_object_set_data(UnsafeMutableRawPointer(cell).assumingMemoryBound(to: GObject.self), indexKey,
                          gpointer(bitPattern: index.map { $0 + 1 } ?? 0))
    }

    static func row(ofCell cell: Widget) -> Int? {
        g_object_get_data(UnsafeMutableRawPointer(cell).assumingMemoryBound(to: GObject.self), indexKey)
            .map { Int(bitPattern: $0) - 1 }
    }

    /// The rows that are built, in `view`, with their widgets.
    func builtRows(in view: Widget) -> [(index: Int, widget: Widget)] {
        var rows: [(Int, Widget)] = []
        var item = gtk_widget_get_first_child(view)
        while let current = item {
            if let cell = gtk_widget_get_first_child(current), let index = Self.row(ofCell: cell) {
                rows.append((index, isList ? current : cell))
            }
            item = gtk_widget_get_next_sibling(current)
        }
        return rows
    }

    /// The first row with `id`.
    func row(_ id: AnyHashable) -> Int? { ids.firstIndex { $0.contains(id) } }
}
