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
    private struct Request {
        let id: AnyHashable
        let anchor: UnitPoint?
        /// Where the target goes, once that is known.
        var goal: Goal?
    }

    private let widget = GTKWeakWidget()
    /// In order: a later one waits for those before it.
    private var requests: [Request] = []
    /// The frames the first request has waited, first to be scrolled to, then
    /// to get there.
    private var frames = 0
    private var ticker: Ticker?
    /// While the first request scrolls a lazy container.
    private var lazyScroll: GTKLazyScroll?

    func set(_ content: UnsafeMutablePointer<GtkWidget>) {
        widget.set(content)
        ticker = nil
        startOver()
        if !requests.isEmpty { gtkOnIdle { self.scroll() } }
    }

    func scroll(to id: AnyHashable, anchor: UnitPoint?) {
        requests.append(Request(id: id, anchor: anchor))
        // On a page that isn't shown they'd pile up.
        if requests.count > 20 { removeFirst() }
        // From an `onChange`: the new content is still being built.
        if GTKViewHost.getCurrentRebuilding() == nil { scroll() } else { gtkOnIdle { self.scroll() } }
    }

    /// Scroll now, or, once new content is laid out and its old offsets are put
    /// back, in one of the next frames.
    private func scroll() {
        _ = widget.with { root in
            while let request = requests.first {
                guard let target = GTKFoundTarget.first(request.id, in: root) else {
                    removeFirst()
                    continue
                }
                let around = Around(target)
                // The last request to a lazy container is the one that counts.
                if let container = around.lazyContainer, isAskedLater(for: container, in: root) {
                    removeFirst()
                    continue
                }
                if let lazyScroll {
                    // Its container may be gone, or not be laid out any more.
                    guard lazyScroll.isDone || frames > 30 else {
                        // A rebuild goes on toward the same place.
                        requests[0].goal = lazyScroll.goal
                        lazyScroll.nextFrame()
                        return wait(on: root)
                    }
                    removeFirst()
                    continue
                }
                guard around.isReady || frames > 5 else { return wait(on: root) }
                // Never laid out, in a tab that isn't shown: there's no place to scroll to.
                guard around.isReady || around.isMapped, let area = GTKScrollArea(around: target.widget) else {
                    removeFirst()
                    continue
                }
                if around.lazyContainer != nil {
                    // Until it is there the request stays: a rebuild in between
                    // begins it again, toward the same place.
                    let scroll = GTKLazyScroll(to: target, id: request.id, in: area, goal: request.goal ?? Goal(request.anchor))
                    frames = 0
                    lazyScroll = scroll
                    scroll.begin()
                    // Rows built in there may have asked for more.
                    guard lazyScroll === scroll else { continue }
                    requests[0].goal = scroll.goal
                    return wait(on: root)
                }
                // First, as what scrolling runs may ask for more.
                removeFirst()
                var goal = Goal(request.anchor)
                area.scroll(to: target.widget, &goal)
            }
            ticker = nil
        }
    }

    private func isAskedLater(for container: Widget, in root: Widget) -> Bool {
        requests.dropFirst().contains { request in
            GTKFoundTarget.first(request.id, in: root).map { Around($0).lazyContainer == container } ?? false
        }
    }

    private func wait(on root: Widget) {
        if ticker == nil { ticker = Ticker(self, on: root) }
    }

    private func removeFirst() {
        requests.removeFirst()
        startOver()
    }

    private func startOver() { (lazyScroll, frames) = (nil, 0) }

    /// What decides when a target can be scrolled to.
    private struct Around {
        var keepers: [GTKScrollKeeper] = []
        /// The widget; for one in a lazy container, which has no size out of
        /// view, the container.
        var sized: Widget
        var isUndecided = false
        /// For a row or a view in one, the innermost that scrolls it.
        var lazyContainer: Widget?

        init(_ target: GTKFoundTarget) {
            sized = target.widget
            if case .row(_, let container) = target { lazyContainer = container }
            // A ScrollView in a lazy row scrolls by itself.
            let area = GTKScrollArea(around: target.widget)?.scrollable
            var isInArea = area != target.widget
            var ancestor = gtk_widget_get_parent(sized)
            while let current = ancestor {
                if GTKLazyScrollTarget.of(current) != nil {
                    sized = current
                    if isInArea { lazyContainer = lazyContainer ?? current }
                }
                if current == area { isInArea = false }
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

// MARK: - Where to (#703)

/// Where a target goes along each axis, as in SwiftUI (measured on macOS).
///
/// With an anchor, that point of the target meets the same point of the visible
/// area. Without one it moves as little as needed: not at all if it is in view,
/// or fills the area, else to the nearer end.
private struct Goal {
    enum Place {
        /// At this part of the target and of the visible area: 0 is the start.
        case at(Double)
        case stay
        /// Without an anchor, before it is known where the target is.
        case nearest
        /// It came from before or after the visible area.
        case from(before: Bool)
    }

    var x: Place, y: Place

    init(_ anchor: UnitPoint?) {
        x = anchor.map { .at($0.x) } ?? .nearest
        y = anchor.map { .at($0.y) } ?? .nearest
    }

    /// The offset for a target `length` long at `start`, now that this is known;
    /// nil: as it is.
    static func offset(_ place: inout Place, start: Double, length: Double, offset: Double, page: Double) -> Double? {
        let rounding = 0.5
        if case .nearest = place {
            let isBefore = start < offset - rounding, isAfter = start + length > offset + page + rounding
            // Both: it fills the area. Neither: it is in view.
            place = isBefore == isAfter ? .stay : .from(before: isBefore)
        }
        if case .from(let before) = place {
            // One longer than the area fills it, from the end it came from.
            place = .at(before == (length > page) ? 1 : 0)
        }
        guard case .at(let part) = place else { return nil }
        return start + part * (length - page)
    }
}

/// The innermost scroll view around a view: only that one moves, along its own
/// axes, as in SwiftUI.
private struct GTKScrollArea {
    /// A GtkViewport, or a lazy container that scrolls by itself.
    let scrollable: Widget
    private let axes: Axis

    /// For a lazy container's row, `view` is the container.
    init?(around view: Widget) {
        var ancestor: Widget? = view
        while let current = ancestor {
            let parent = gtk_widget_get_parent(current)
            ancestor = parent
            if GTKLazyScrollTarget.of(current) != nil {
                // In a ScrollView it is in a box as long as its rows.
                if GTKLazySlice.isSlice(parent) { continue }
                let isVertical = gtk_orientable_get_orientation(OpaquePointer(current)) == GTK_ORIENTATION_VERTICAL
                (scrollable, axes) = (current, isVertical ? .vertical : .horizontal)
                return
            }
            guard current != view, isA(current, gtk_viewport_get_type()) else { continue }
            if let parent, isA(parent, gtk_scrolled_window_get_type()) {
                var policies = (GTK_POLICY_NEVER, GTK_POLICY_NEVER)
                gtk_scrolled_window_get_policy(OpaquePointer(parent), &policies.0, &policies.1)
                // A frame that clips its content doesn't scroll.
                if policies.0 == GTK_POLICY_EXTERNAL || policies.1 == GTK_POLICY_EXTERNAL { continue }
            }
            let isList = gtk_viewport_get_child(OpaquePointer(current)).map { isA($0, gtk_list_box_get_type()) } ?? false
            (scrollable, axes) = (current, isList ? .vertical : [.horizontal, .vertical])
            return
        }
        return nil
    }

    private func adjustment(_ axis: Axis) -> UnsafeMutablePointer<GtkAdjustment>? {
        axis == .vertical ? gtk_scrollable_get_vadjustment(OpaquePointer(scrollable))
                          : gtk_scrollable_get_hadjustment(OpaquePointer(scrollable))
    }

    /// Where `view` is in the whole content, by the last layout.
    private func frame(of view: Widget) -> graphene_rect_t? {
        var view = view
        // A row of a List has padding, which is part of it.
        if let parent = gtk_widget_get_parent(view) {
            if isA(parent, gtk_list_box_row_get_type()) {
                view = parent
            } else if GTKLazyScrollTarget.row(ofCell: parent) != nil, let row = gtk_widget_get_parent(parent),
                      let list = gtk_widget_get_parent(row), GTKLazyScrollTarget.of(list)?.isList == true {
                view = row
            }
        }
        var rect = graphene_rect_t()
        // A lazy stack with an id, as a ScrollView's whole content.
        if view == scrollable {
            rect.size.width = Float(adjustment(.horizontal).map { gtk_adjustment_get_upper($0) } ?? 0)
            rect.size.height = Float(adjustment(.vertical).map { gtk_adjustment_get_upper($0) } ?? 0)
            return rect
        }
        if !isA(scrollable, gtk_viewport_get_type()) {
            guard gtk_widget_compute_bounds(view, scrollable, &rect) != 0 else { return nil }
            rect.origin.x += Float(adjustment(.horizontal).map { gtk_adjustment_get_value($0) } ?? 0)
            rect.origin.y += Float(adjustment(.vertical).map { gtk_adjustment_get_value($0) } ?? 0)
            return rect
        }
        // The content's coordinates start inside its CSS padding and border.
        var bounds = graphene_rect_t()
        guard let content = gtk_viewport_get_child(OpaquePointer(scrollable)),
              gtk_widget_compute_bounds(view, content, &rect) != 0,
              gtk_widget_compute_bounds(content, content, &bounds) != 0 else { return nil }
        let isRTL = gtk_widget_get_direction(content) == GTK_TEXT_DIR_RTL
        let left = isRTL ? gtk_widget_get_margin_end(content) : gtk_widget_get_margin_start(content)
        rect.origin.x += Float(left) - bounds.origin.x
        rect.origin.y += Float(gtk_widget_get_margin_top(content)) - bounds.origin.y
        return rect
    }

    /// Whether `view` is partly in view, along the axes this scrolls.
    func shows(_ view: Widget) -> Bool {
        guard let frame = frame(of: view) else { return false }
        func isIn(_ axis: Axis, _ start: Float, _ length: Float) -> Bool {
            guard axes.contains(axis), let adjustment = adjustment(axis) else { return true }
            let offset = gtk_adjustment_get_value(adjustment)
            return Double(start + length) >= offset && Double(start) <= offset + gtk_adjustment_get_page_size(adjustment)
        }
        return isIn(.horizontal, frame.origin.x, frame.size.width) && isIn(.vertical, frame.origin.y, frame.size.height)
    }

    /// Scroll to `view`. Returns whether it was there already.
    @discardableResult
    func scroll(to view: Widget, _ goal: inout Goal) -> Bool {
        // Also if it is there already.
        leavesItsOffset()
        guard var frame = frame(of: view) else { return true }
        let ahead = GTKLazySlice.ahead(around: view, in: scrollable)
        frame.origin.x += Float(ahead.x)
        frame.origin.y += Float(ahead.y)
        func move(_ axis: Axis, _ place: inout Goal.Place, _ start: Float, _ length: Float) -> Bool {
            guard axes.contains(axis), let adjustment = adjustment(axis) else { return true }
            let before = gtk_adjustment_get_value(adjustment)
            guard let offset = Goal.offset(&place, start: Double(start), length: Double(length), offset: before,
                                           page: gtk_adjustment_get_page_size(adjustment)) else { return true }
            let end = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment)
            let wanted = max(gtk_adjustment_get_lower(adjustment), min(offset, end))
            guard abs(wanted - before) > 0.5 else { return true }
            gtk_adjustment_set_value(adjustment, wanted)
            return false
        }
        let isThere = (move(.horizontal, &goal.x, frame.origin.x, frame.size.width),
                       move(.vertical, &goal.y, frame.origin.y, frame.size.height))
        guard ahead != (0, 0) else { return isThere.0 && isThere.1 }
        GTKLazySlice.place(around: view, in: scrollable)
        return false
    }

    /// As far as `distance` and half a page on from where the list `view` is. Returns whether that moved it.
    func scroll(by distance: Double, back: Bool, _ axis: Axis, around view: Widget) -> Bool {
        guard let adjustment = adjustment(axis) else { return false }
        let moved = GTKLazySlice.ahead(around: view, in: scrollable), ahead = axis == .vertical ? moved.y : moved.x
        let before = gtk_adjustment_get_value(adjustment), distance = distance + gtk_adjustment_get_page_size(adjustment) / 2
        gtk_adjustment_set_value(adjustment, before + ahead + (back ? -distance : distance))
        GTKLazySlice.place(around: view, in: scrollable)
        return abs(gtk_adjustment_get_value(adjustment) - before - ahead) > 0.5
    }

    /// Don't put an offset from before a rebuild back any more.
    func leavesItsOffset() {
        if let parent = gtk_widget_get_parent(scrollable) { GTKScrollKeeper.of(parent)?.scrolledElsewhere() }
    }
}

/// Scrolls to a row of a lazy container, or a view in one.
///
/// GTK has no way to scroll its lists to a given offset that stays right: where
/// a row is out of view is an estimate, until the rows there are laid out. So
/// GTK brings the row into view first. Then its place is known, and the offset
/// is corrected after each layout until it stays, before the frame is drawn.
private final class GTKLazyScroll {
    private(set) var goal: Goal
    private(set) var isDone = false
    private let id: AnyHashable
    private let area: GTKScrollArea
    /// The innermost lazy container around the target, and its row.
    private let container: Widget
    private let row: Int?
    /// The target, if it is a view in the row: the row may be built anew.
    private let viewInRow: GTKWeakWidget?
    private let weakArea = GTKWeakWidget()
    private let weakContainer = GTKWeakWidget()
    private var isPlaced = false
    private var hasGoneOn = false
    private var wentBack: Bool?
    private var reach = 1.0
    private var layouts = 0, heldLayouts = 0, asked = 0
    private var clock: gpointer?
    private var handler: gulong = 0

    init(to target: GTKFoundTarget, id: AnyHashable, in area: GTKScrollArea, goal: Goal) {
        (self.id, self.area, self.goal) = (id, area, goal)
        switch target {
        case .row(let index, let list): (container, row, viewInRow) = (list, index, nil)
        case .view(let view):
            var cell = view, list = gtk_widget_get_parent(view)
            var row = GTKLazyScrollTarget.row(ofCell: view)
            while let current = list, GTKLazyScrollTarget.of(current) == nil {
                row = GTKLazyScrollTarget.row(ofCell: current) ?? row
                (cell, list) = (current, gtk_widget_get_parent(current))
            }
            (container, self.row, viewInRow) = (list ?? cell, row, GTKWeakWidget())
            viewInRow?.set(view)
        }
        weakArea.set(area.scrollable)
        weakContainer.set(container)
    }

    deinit { stop() }

    /// The target's widget, if it is built.
    private var view: Widget? {
        guard let viewInRow else {
            return GTKLazyScrollTarget.of(container)?.builtRows(in: container).first { $0.index == row }?.widget
        }
        if let view = viewInRow.with({ gtk_widget_is_ancestor($0, container) != 0 ? $0 : nil }) { return view }
        guard case .view(let view)? = GTKFoundTarget.first(id, in: container) else { return nil }
        viewInRow.set(view)
        return view
    }

    /// A view in a row has its place once the row is in view: the row can be
    /// longer than that.
    private var rowWidget: Widget? {
        GTKLazyScrollTarget.of(container)?.builtRows(in: container).first { $0.index == row }?.widget
    }

    func begin() {
        if let view, gtk_widget_get_mapped(view) != 0, area.shows(rowWidget ?? view) {
            // Scrolled to after the layout: the offset may be newer than this one.
            isPlaced = true
        } else {
            comeFromOutside()
            ask()
        }
        guard let frameClock = gtk_widget_get_frame_clock(area.scrollable) else { return finish() }
        clock = gpointer(frameClock)
        g_object_ref(clock)
        handler = g_signal_connect_data(clock, "layout", unsafeBitCast({ _, data in
            Unmanaged<GTKLazyScroll>.fromOpaque(data!).takeUnretainedValue().laidOut()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 1)) // G_CONNECT_AFTER
        gtk_widget_queue_allocate(area.scrollable)
    }

    /// Lay out again to see whether it stays there. Not in the same frame: a
    /// ScrollView follows a list deeper in it after the layout.
    func nextFrame() { _ = weakArea.with { gtk_widget_queue_allocate($0) } }

    /// Without an anchor, the side it comes from decides where it goes.
    private func comeFromOutside() {
        guard let row, let rows = GTKLazyScrollTarget.of(container)?.builtRows(in: container) else { return }
        let first = rows.filter { gtk_widget_get_mapped($0.widget) != 0 && area.shows($0.widget) }.map(\.index).min()
        let isVertical = gtk_orientable_get_orientation(OpaquePointer(container)) == GTK_ORIENTATION_VERTICAL
        let isMirrored = !isVertical && gtk_widget_get_direction(container) == GTK_TEXT_DIR_RTL
        let isBefore: Bool
        if let first { isBefore = (row < first) != isMirrored }
        else if let out = GTKLazySlice.isBeforeView(gtk_widget_get_parent(container)) { isBefore = out }
        else { return }
        if isVertical, case .nearest = goal.y { goal.y = .from(before: isBefore) }
        if !isVertical, case .nearest = goal.x { goal.x = .from(before: isBefore) }
    }

    /// GTK scrolls there in its next layout.
    private func ask() {
        asked += 1
        area.leavesItsOffset()
        GTKLazySlice.reveal(gtk_widget_get_parent(container))
        if let row { GTKLazyScrollTarget.of(container)?.scroll(container, to: row) }
    }

    private func laidOut() {
        guard weakArea.with({ _ in }) != nil, weakContainer.with({ _ in }) != nil else { return finish() }
        layouts += 1
        guard layouts < 30 else { return finish() }
        guard let view, gtk_widget_get_mapped(view) != 0, isPlaced || isBroughtIn(rowWidget ?? view) else {
            // GTK would go back to where it stopped.
            if goOnFromRowsInView() { hasGoneOn = true }
            else if !hasGoneOn, layouts % 4 == 0, asked < 4 { ask() }
            return
        }
        isPlaced = true
        heldLayouts = area.scroll(to: view, &goal) ? heldLayouts + 1 : 0
        if heldLayouts >= 2 { finish() }
    }

    /// GTK doesn't get to a row that is longer than it had estimated, or stops
    /// right before it: go on from the rows in view, as far as the target is
    /// by their length. Returns whether that scrolled.
    private func goOnFromRowsInView() -> Bool {
        guard let row, let rows = GTKLazyScrollTarget.of(container)?.builtRows(in: container) else { return false }
        let shown = rows.filter { gtk_widget_get_mapped($0.widget) != 0 && isBroughtIn($0.widget) }
        guard let first = shown.map(\.index).min(), let last = shown.map(\.index).max(),
              row < first || row > last else { return false }
        let isVertical = gtk_orientable_get_orientation(OpaquePointer(container)) == GTK_ORIENTATION_VERTICAL
        let isMirrored = !isVertical && gtk_widget_get_direction(container) == GTK_TEXT_DIR_RTL
        let isBack = (row < first) != isMirrored
        var start = Double.infinity, end = -Double.infinity
        for (_, widget) in shown {
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(widget, container, &bounds) != 0 else { continue }
            let origin = Double(isVertical ? bounds.origin.y : bounds.origin.x)
            start = min(start, origin)
            end = max(end, origin + Double(isVertical ? bounds.size.height : bounds.size.width))
        }
        guard start < end else { return false }
        // Past it and back: the rows differ much in length, so go less far.
        if let wentBack, wentBack != isBack { reach /= 2 }
        wentBack = isBack
        let between = Double(row < first ? first - row - 1 : row - last - 1)
        let extent = Double(isVertical ? gtk_widget_get_height(container) : gtk_widget_get_width(container))
        let distance = max(0, isBack ? -start : end - extent) + between * (end - start) / Double(shown.count) * reach
        return area.scroll(by: distance, back: isBack, isVertical ? .vertical : .horizontal, around: container)
    }

    /// Whether the container shows it: GTK may keep a row elsewhere built.
    private func isBroughtIn(_ view: Widget) -> Bool {
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_bounds(view, container, &bounds) != 0 else { return false }
        return bounds.origin.x + bounds.size.width >= 0 && bounds.origin.y + bounds.size.height >= 0
            && bounds.origin.x <= Float(gtk_widget_get_width(container))
            && bounds.origin.y <= Float(gtk_widget_get_height(container))
    }

    private func finish() {
        isDone = true
        stop()
    }

    private func stop() {
        guard handler != 0, let clock else { return }
        // Closing the window may have removed the clock's handlers already.
        if g_signal_handler_is_connected(clock, handler) != 0 { g_signal_handler_disconnect(clock, handler) }
        g_object_unref(clock)
        (self.clock, handler) = (nil, 0)
    }
}
