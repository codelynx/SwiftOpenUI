import SwiftOpenUI
import CGTK
import CGTKBridge

// MARK: - What a ScrollViewProxy can reach
//
// As in SwiftUI, a proxy reaches only its own reader's content, readers
// nested in it included: never a view outside it, or in a sheet or popover
// opened from it. The first match in the content wins (#599).

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func object(_ widget: Widget) -> UnsafeMutablePointer<GObject> {
    UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
}

/// The ids `scrollTo` finds a widget by. Kept on the widget, so they go with it.
private final class GTKScrollIDs {
    static let key = "gtk-swift-scroll-ids"
    var ids: Set<AnyHashable> = []

    static func of(_ widget: Widget) -> GTKScrollIDs? {
        g_object_get_data(object(widget), key).map { Unmanaged<GTKScrollIDs>.fromOpaque($0).takeUnretainedValue() }
    }
}

/// Let `scrollTo(id)` find `widget`. It can have several ids: a view with
/// `.id()` in a row of a `ForEach`.
func gtkMarkScrollTarget(_ widget: UnsafeMutablePointer<GtkWidget>, id: AnyHashable) {
    if let marked = GTKScrollIDs.of(widget) {
        marked.ids.insert(id)
        return
    }
    let marked = GTKScrollIDs()
    marked.ids = [id]
    g_object_set_data_full(object(widget), GTKScrollIDs.key, Unmanaged.passRetained(marked).toOpaque(),
                           { Unmanaged<GTKScrollIDs>.fromOpaque($0!).release() })
}

/// Render the view at `path` below its container. A row of a `ForEach` is
/// found by its element's id; of several views in a row, the first.
func gtkRenderElement(at path: ViewPath, _ render: () -> OpaquePointer) -> OpaquePointer {
    let widget = withViewPath(path, render)
    gtkMarkScrollTarget(widgetFromOpaque(widget), path: path)
    return widget
}

func gtkMarkScrollTarget(_ widget: UnsafeMutablePointer<GtkWidget>, path: ViewPath) {
    for case .element(let id) in path.components { gtkMarkScrollTarget(widget, id: id) }
}

private func isA(_ widget: Widget, _ type: GType) -> Bool {
    g_type_check_instance_is_a(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self), type) != 0
}

/// What to scroll to: a view, or a row of a lazy container, which may have no
/// widget yet.
private enum GTKFoundTarget {
    case view(Widget)
    case row(Int, of: Widget)

    var widget: Widget {
        switch self { case .view(let widget), .row(_, let widget): widget }
    }

    /// The first with `id` in `root`.
    static func first(_ id: AnyHashable, in root: Widget) -> GTKFoundTarget? {
        if GTKScrollIDs.of(root)?.ids.contains(id) == true { return .view(root) }
        if let row = GTKLazyScrollTarget.of(root)?.row(id) { return .row(row, of: root) }
        // In a GtkStack (tabs, pages, ViewThatFits), the shown page comes first.
        let shown = isA(root, gtk_stack_get_type()) ? gtk_stack_get_visible_child(OpaquePointer(root)) : nil
        if let shown, let found = first(id, in: shown) { return found }
        var child = gtk_widget_get_first_child(root)
        while let current = child {
            // A popover is a child of the view it points to, not in the content.
            if current != shown, !gtkIsPopover(current), let found = first(id, in: current) { return found }
            child = gtk_widget_get_next_sibling(current)
        }
        return nil
    }
}

/// A reader's content, and what it was asked to scroll to. Kept by the reader's
/// identity: a proxy from before a rebuild finds the new content, and so does a
/// request the rebuild came before.
final class GTKReaderContent {
    private let widget = GTKWeakWidget()
    /// In order: a later one waits for those before it.
    private var requests: [AnyHashable] = []
    /// The frames the first request has waited, first to be scrolled to, then
    /// to be asked for again.
    private var frames = 0
    /// Whether it was scrolled to once, in a lazy container.
    private var isBegun = false
    private var ticker: Ticker?

    func set(_ content: UnsafeMutablePointer<GtkWidget>) {
        widget.set(content)
        ticker = nil
        startOver()
        if !requests.isEmpty { gtkOnIdle { self.scroll() } }
    }

    func scroll(to id: AnyHashable) {
        requests.append(id)
        // On a page that isn't shown they'd pile up.
        if requests.count > 20 { removeFirst() }
        // From an `onChange`: the new content is still being built.
        if GTKViewHost.getCurrentRebuilding() == nil { scroll() } else { gtkOnIdle { self.scroll() } }
    }

    /// Scroll now, or, once new content is laid out and its old offsets are put
    /// back, in one of the next frames.
    private func scroll() {
        _ = widget.with { root in
            while let id = requests.first {
                if let target = GTKFoundTarget.first(id, in: root) {
                    let around = Around(target)
                    // The last request to a lazy container is the one that counts.
                    if let container = around.lazyContainer, isAskedLater(for: container, in: root) {
                        requests.removeFirst()
                        if isBegun { startOver() }
                        continue
                    }
                    // Again in the second frame: the first call is before that
                    // frame's layout.
                    guard isBegun ? frames >= 2 : around.isReady || frames > 5 else { return wait(on: root) }
                    // A lazy container scrolls in its next layout, by an estimate of
                    // where a row is until the rows there are laid out, and can stop
                    // a little short. So ask again after that. Until then the request
                    // stays: a rebuild in between begins it again.
                    if around.lazyContainer != nil, !isBegun, around.isReady || around.isMapped {
                        (isBegun, frames) = (true, 0)
                        around.scroll(to: target)
                        return wait(on: root)
                    }
                    // First, as what scrolling runs may ask for more.
                    removeFirst()
                    // Never laid out, in a tab that isn't shown: there's no place to scroll to.
                    if around.isReady || around.isMapped { around.scroll(to: target) }
                } else {
                    removeFirst()
                }
            }
            ticker = nil
        }
    }

    private func isAskedLater(for container: Widget, in root: Widget) -> Bool {
        requests.dropFirst().contains { id in
            GTKFoundTarget.first(id, in: root).map { Around($0).lazyContainer == container } ?? false
        }
    }

    private func wait(on root: Widget) {
        if ticker == nil { ticker = Ticker(self, on: root) }
    }

    private func removeFirst() {
        requests.removeFirst()
        startOver()
    }

    private func startOver() { (isBegun, frames) = (false, 0) }

    /// What decides when a target can be scrolled to.
    private struct Around {
        var keepers: [GTKScrollKeeper] = []
        /// The widget; for one in a lazy container, which has no size out of
        /// view, the container.
        var sized: Widget
        var isUndecided = false
        /// For a row or a view in one, the innermost.
        var lazyContainer: Widget?

        init(_ target: GTKFoundTarget) {
            sized = target.widget
            if case .row(_, let container) = target { lazyContainer = container }
            var ancestor = gtk_widget_get_parent(sized)
            while let current = ancestor {
                if GTKLazyScrollTarget.of(current) != nil {
                    sized = current
                    lazyContainer = lazyContainer ?? current
                }
                if let keeper = GTKScrollKeeper.of(current) { keepers.append(keeper) }
                if g_object_get_data(object(current), gtkViewThatFitsIsUndecided) != nil { isUndecided = true }
                ancestor = gtk_widget_get_parent(current)
            }
        }

        /// Not waited for long: a view may have no size, and content that got
        /// shorter never reaches its old offset.
        var isReady: Bool {
            (gtk_widget_get_width(sized) > 0 || gtk_widget_get_height(sized) > 0)
                && !isUndecided && !keepers.contains(where: \.isWaitingToRestore)
        }

        var isMapped: Bool { gtk_widget_get_mapped(sized) != 0 }

        func scroll(to target: GTKFoundTarget) {
            keepers.forEach { $0.scrolledElsewhere() }
            switch target {
            case .view(let view): gtkScrollIntoView(view)
            case .row(let index, let container): GTKLazyScrollTarget.of(container)?.scroll(container, to: index)
            }
        }
    }

    /// Tries again on each frame, until another takes its place.
    private final class Ticker {
        weak var content: GTKReaderContent?

        init(_ content: GTKReaderContent, on root: Widget) {
            self.content = content
            gtk_widget_add_tick_callback(root, { _, _, data in
                let ticker = Unmanaged<Ticker>.fromOpaque(data!).takeUnretainedValue()
                guard let content = ticker.content, content.ticker === ticker else { return 0 }
                content.frames += 1
                content.scroll()
                return content.ticker === ticker ? 1 : 0
            }, Unmanaged.passRetained(self).toOpaque(), { Unmanaged<Ticker>.fromOpaque($0!).release() })
        }
    }
}

/// Bring `view` into view in every scroll view around it, moving each as little
/// as needed.
private func gtkScrollIntoView(_ view: Widget) {
    // Where the view is in `inner`: its content's coordinates, less the offset.
    // Its widgets' positions are those of the last layout.
    var inner = view, rect = graphene_rect_t()
    guard gtk_widget_compute_bounds(view, view, &rect) != 0 else { return }
    var ancestor = gtk_widget_get_parent(view)
    while let current = ancestor {
        ancestor = gtk_widget_get_parent(current)
        if GTKLazyScrollTarget.of(current) != nil {
            // A lazy container scrolls to a view in one of its rows only for
            // the focus.
            let wasFocusable = gtk_widget_get_focusable(view)
            gtk_widget_set_focusable(view, 1)
            gtk_widget_grab_focus(view)
            gtk_widget_set_focusable(view, wasFocusable)
            return
        }
        guard isA(current, gtk_viewport_get_type()),
              let content = gtk_viewport_get_child(OpaquePointer(current)) else { continue }
        var origin = graphene_point_t(x: 0, y: 0), place = graphene_point_t()
        // A widget's coordinates start inside its CSS padding and border.
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_point(inner, content, &origin, &place) != 0,
              gtk_widget_compute_bounds(content, content, &bounds) != 0 else { return }
        let isRTL = gtk_widget_get_direction(content) == GTK_TEXT_DIR_RTL
        let left = isRTL ? gtk_widget_get_margin_end(content) : gtk_widget_get_margin_start(content)
        rect.origin.x += place.x - bounds.origin.x + Float(left)
        rect.origin.y += place.y - bounds.origin.y + Float(gtk_widget_get_margin_top(content))
        rect.origin.x -= Float(reveal(rect.origin.x, rect.size.width, gtk_scrollable_get_hadjustment(OpaquePointer(current))))
        rect.origin.y -= Float(reveal(rect.origin.y, rect.size.height, gtk_scrollable_get_vadjustment(OpaquePointer(current))))
        inner = current
    }
}

/// Show `length` points from `start`; the start, if there isn't room for all.
/// Returns the offset.
private func reveal(_ start: Float, _ length: Float, _ adjustment: UnsafeMutablePointer<GtkAdjustment>?) -> Double {
    guard let adjustment else { return 0 }
    let (start, end) = (Double(start), Double(start + length))
    let page = gtk_adjustment_get_page_size(adjustment), value = gtk_adjustment_get_value(adjustment)
    if start < value || end - start > page {
        gtk_adjustment_set_value(adjustment, start)
    } else if end > value + page {
        gtk_adjustment_set_value(adjustment, end - page)
    }
    return gtk_adjustment_get_value(adjustment)
}
