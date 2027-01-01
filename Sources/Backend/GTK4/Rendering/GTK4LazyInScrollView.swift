import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Lazy stacks and grids in a ScrollView (#558)
//
// GtkListView and GtkGridView build only the rows they show, and find those by
// scrolling themselves. On their own they get a scrolled window. In a
// ScrollView along the same axis they must not: they are as long as their rows
// and scroll with what is around them.
// - As the ScrollView's whole content, the list is its scrolled window's child.
// - Anywhere deeper (padded, below a header, in a view of its own), it is in a
//   box as long as all its rows, and gets only the part of the box in view,
//   scrolled to match. So it still builds only the rows there.

private struct GTKScrollAxesKey: EnvironmentKey {
    static let defaultValue: Axis = []
}

private struct GTKListIsScrollViewsContentKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The axes along which a ScrollView around this view scrolls it.
    var gtkScrollAxes: Axis {
        get { self[GTKScrollAxesKey.self] }
        set { self[GTKScrollAxesKey.self] = newValue }
    }

    /// Whether this view is a lazy list and a ScrollView's whole content.
    var gtkListIsScrollViewsContent: Bool {
        get { self[GTKListIsScrollViewsContentKey.self] }
        set { self[GTKListIsScrollViewsContentKey.self] = newValue }
    }
}

/// Render `body` as scrolled along `axes`, in addition to those around it.
func gtkScrolled<R>(along axes: Axis, listIsContent: Bool = false, _ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    var environment = previous
    environment.gtkScrollAxes.formUnion(axes)
    environment.gtkListIsScrollViewsContent = listIsContent
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

/// A view that is a lazy list along an axis.
protocol GTKLazyScrollContent {
    var gtkLazyAxis: Axis { get }
}

extension LazyVStack: GTKLazyScrollContent { var gtkLazyAxis: Axis { .vertical } }
extension LazyVGrid: GTKLazyScrollContent { var gtkLazyAxis: Axis { .vertical } }
extension LazyHStack: GTKLazyScrollContent { var gtkLazyAxis: Axis { .horizontal } }
extension LazyHGrid: GTKLazyScrollContent { var gtkLazyAxis: Axis { .horizontal } }

/// The widget for `list`, a GtkListView or GtkGridView, in a ScrollView along
/// its axis; nil where there is none.
func gtkLazyListInScrollView(
    _ list: UnsafeMutablePointer<GtkWidget>, _ orientation: GtkOrientation
) -> UnsafeMutablePointer<GtkWidget>? {
    let horizontal = orientation == GTK_ORIENTATION_HORIZONTAL
    let environment = getCurrentEnvironment()
    if environment.gtkListIsScrollViewsContent {
        gtk_widget_set_hexpand(list, 1)
        gtk_widget_set_vexpand(list, 1)
        return list
    }
    guard environment.gtkScrollAxes.contains(horizontal ? .horizontal : .vertical) else { return nil }
    return GTKLazySlice.box(list, horizontal: horizontal)
}

/// Have `list`, a GtkListView or GtkGridView, go where its offset along
/// `orientation` is set to. Two bugs of GTK (seen in 4.14 and 4.22) are in the
/// way; both are mended by giving it the offset again after a layout, before
/// that is drawn:
/// - The first time it is scrolled past the rows it has built, it can build
///   none there and stay empty: a click far down the scrollbar, for example.
/// - It looks up the row at an offset in the last layout. A GtkGridView can
///   find one there that has no place yet, mostly if the offset is set several
///   times before the next layout, and jump to it: back to the end, for example.
/// Call this once the list has its adjustments: its handler must run first.
/// `isWhole`: all of the range is the list's, which may turn out longer.
func gtkKeepListAtItsOffset(
    _ list: UnsafeMutablePointer<GtkWidget>, _ orientation: GtkOrientation, isWhole: Bool = true
) {
    let scrollable = OpaquePointer(list)
    guard let adjustment = orientation == GTK_ORIENTATION_HORIZONTAL
        ? gtk_scrollable_get_hadjustment(scrollable) : gtk_scrollable_get_vadjustment(scrollable) else { return }
    let offset = GTKListOffset(list: list, adjustment: adjustment, isWhole: isWhole)
    g_signal_connect_data(gpointer(adjustment), "value-changed", unsafeBitCast({ _, data in
        Unmanaged<GTKListOffset>.fromOpaque(data!).takeUnretainedValue().changed()
    } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self), Unmanaged.passRetained(offset).toOpaque(),
    { data, _ in Unmanaged<GTKListOffset>.fromOpaque(data!).release() }, GConnectFlags(rawValue: 0))
    g_object_set_data_full(
        UnsafeMutableRawPointer(list).assumingMemoryBound(to: GObject.self), GTKListOffset.key,
        Unmanaged.passRetained(offset).toOpaque(), { Unmanaged<GTKListOffset>.fromOpaque($0!).release() })
}

/// `list` is about to be scrolled to one of its rows: the offset it was given
/// before that no longer counts.
func gtkForgetOffsetGiven(to list: UnsafeMutablePointer<GtkWidget>) {
    guard let data = g_object_get_data(
        UnsafeMutableRawPointer(list).assumingMemoryBound(to: GObject.self), GTKListOffset.key) else { return }
    Unmanaged<GTKListOffset>.fromOpaque(data).takeUnretainedValue().forget()
}

/// Owned by its handler on the adjustment, and by the list.
private final class GTKListOffset {
    static let key = "gtk-swift-list-offset"
    private let list: UnsafeMutablePointer<GtkWidget>
    private let adjustment: UnsafeMutablePointer<GtkAdjustment>
    private let isWhole: Bool
    private var last: Double
    /// Since the last layout: the offset last asked for and the greatest one
    /// then, how often it was asked for, and whether it went past a page.
    private var wanted = (value: 0.0, greatest: 0.0)
    private var changes = 0
    private var jumped = false
    /// The frame clock's "layout" handler, while an offset is asked for.
    private var clock: gpointer?
    private var handler: gulong = 0

    init(list: UnsafeMutablePointer<GtkWidget>, adjustment: UnsafeMutablePointer<GtkAdjustment>, isWhole: Bool) {
        (self.list, self.adjustment, self.isWhole) = (list, adjustment, isWhole)
        last = gtk_adjustment_get_value(adjustment)
    }

    deinit { stopWaiting() }

    private var page: Double { gtk_adjustment_get_page_size(adjustment) }
    private var greatest: Double { max(0, gtk_adjustment_get_upper(adjustment) - page) }

    /// Whether the list listens to its offset. It does not while it sets the
    /// offset itself, nor once it is gone.
    private var listListens: Bool {
        gtk_swift_signal_is_heard(gpointer(adjustment), gpointer(list)) != 0
    }

    func changed() {
        let value = gtk_adjustment_get_value(adjustment)
        defer { last = value }
        guard listListens else { return }
        wanted = (value, greatest)
        changes += 1
        jumped = jumped || abs(value - last) > page
        guard handler == 0, changes > 1 || jumped, gtk_widget_get_mapped(list) != 0,
              let frameClock = gtk_widget_get_frame_clock(list) else { return }
        clock = gpointer(frameClock)
        g_object_ref(clock)
        handler = g_signal_connect_data(clock, "layout", unsafeBitCast({ _, data in
            Unmanaged<GTKListOffset>.fromOpaque(data!).takeUnretainedValue().laidOut()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 1)) // G_CONNECT_AFTER
        gtk_widget_queue_allocate(list)
    }

    private func stopWaiting() {
        guard handler != 0, let clock else { return }
        // Closing the window may have removed the clock's handlers already.
        if g_signal_handler_is_connected(clock, handler) != 0 {
            g_signal_handler_disconnect(clock, handler)
        }
        g_object_unref(clock)
        (self.clock, handler) = (nil, 0)
    }

    func forget() {
        stopWaiting()
        (changes, jumped) = (0, false)
    }

    private func laidOut() {
        let jumped = self.jumped
        forget()
        guard listListens else { return }
        // Rows it has now measured move the offset, but not by much; the end
        // stays the end.
        var target = min(wanted.value, greatest)
        if isWhole, wanted.greatest > 0 { target = wanted.value / wanted.greatest * greatest }
        if abs(gtk_adjustment_get_value(adjustment) - target) > page {
            gtk_adjustment_set_value(adjustment, target)
        } else if jumped {
            gtk_swift_adjustment_value_changed(adjustment)
        }
    }
}

/// The box of a lazy list deeper in a ScrollView.
final class GTKLazySlice {
    typealias Widget = UnsafeMutablePointer<GtkWidget>
    private static let key = "gtk-swift-lazy-slice"
    private let box: Widget
    private let list: Widget
    private let horizontal: Bool
    /// The list's own offset and page.
    private let inner: UnsafeMutablePointer<GtkAdjustment>
    /// The ScrollView's viewport, and its offset, while the box is in it.
    private var viewport: Widget?
    private var outer: UnsafeMutablePointer<GtkAdjustment>?
    private var outerHandler: gulong = 0
    /// On screen, with no ScrollView around: it shows the whole list.
    private var isAlone = false
    /// The box is setting the list's offset: it isn't the list's own wish.
    private var placing = false
    /// How far the list has moved itself since it was placed: the ScrollView
    /// follows before the next frame.
    private var ahead = 0.0
    /// The offset the box last gave the list.
    private var lastStart = 0.0
    private var following: guint = 0

    /// `list`, a GtkListView or GtkGridView, in a box.
    static func box(_ list: Widget, horizontal: Bool) -> Widget {
        let box = gtk_box_new(horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL, 0)!
        let slice = GTKLazySlice(box: box, list: list, horizontal: horizontal)
        g_object_set_data_full(object(box), key, Unmanaged.passRetained(slice).toOpaque()) {
            Unmanaged<GTKLazySlice>.fromOpaque($0!).release()
        }
        slice.install()
        return box
    }

    private init(box: Widget, list: Widget, horizontal: Bool) {
        self.box = box
        self.list = list
        self.horizontal = horizontal
        inner = gtk_adjustment_new(0, 0, 0, 0, 0, 0)!
        g_object_ref_sink(gpointer(inner))
    }

    deinit {
        if following != 0 { g_source_remove(following) }
        detach()
        g_object_unref(gpointer(inner))
    }

    private static func object(_ widget: Widget) -> UnsafeMutablePointer<GObject> {
        UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    }

    private static func of(_ widget: Widget?) -> GTKLazySlice? {
        widget.flatMap { g_object_get_data(object($0), key) }
            .map { Unmanaged<GTKLazySlice>.fromOpaque($0).takeUnretainedValue() }
    }

    static func isSlice(_ widget: Widget?) -> Bool { of(widget) != nil }

    /// How far the lists around `view`, in `area`, have moved themselves since
    /// they were placed: the ScrollView is still to follow.
    static func ahead(around view: Widget, in area: Widget) -> (x: Double, y: Double) {
        var distance = (x: 0.0, y: 0.0)
        forEach(around: view, in: area) { slice in
            let moved = gtk_adjustment_get_value(slice.inner) - slice.lastStart
            if slice.horizontal { distance.x += moved } else { distance.y += moved }
        }
        return distance
    }

    /// The ScrollView is where it should be: put the lists around `view` back
    /// to what it shows of them.
    static func place(around view: Widget, in area: Widget) {
        forEach(around: view, in: area) { slice in
            slice.ahead = 0
            slice.scrolled()
        }
    }

    /// Whether the one in `box` is out of view, before what is shown or after
    /// it; nil: it's in view.
    static func isBeforeView(_ box: Widget?) -> Bool? {
        guard let last = of(box)?.last else { return nil }
        if last.position >= last.page { return false }
        return last.position + last.length <= 0 ? true : nil
    }

    /// Out of view a list has no room to scroll in: bring the nearer end of the
    /// one in `box` into view.
    static func reveal(_ box: Widget?) {
        guard let slice = of(box), let last = slice.last, let outer = slice.outer else { return }
        let end = last.position + last.length
        var distance = 0
        if last.position >= last.page { distance = last.position - last.page + min(last.page, last.length) }
        if end <= 0 { distance = end - min(last.page, last.length) }
        guard distance != 0 else { return }
        gtk_adjustment_set_value(outer, last.offset + Double(distance))
    }

    private static func forEach(around view: Widget, in area: Widget, _ body: (GTKLazySlice) -> Void) {
        var ancestor: Widget? = view
        while let current = ancestor, current != area {
            if let slice = of(current) { body(slice) }
            ancestor = gtk_widget_get_parent(current)
        }
    }

    private func install() {
        let scrollable = OpaquePointer(list)
        if horizontal {
            gtk_scrollable_set_hadjustment(scrollable, inner)
        } else {
            gtk_scrollable_set_vadjustment(scrollable, inner)
        }
        // As wide as it can be, like a lazy stack; its length is its rows'.
        gtk_widget_set_hexpand(box, horizontal ? 0 : 1)
        gtk_widget_set_vexpand(box, horizontal ? 1 : 0)
        gtk_box_append(boxPointer(box), list)
        gtk_swift_widget_set_layout_manager(box, gtk_swift_custom_layout_new(
            { widget in
                GTKLazySlice.of(widget)?.horizontal == true ? GTK_SIZE_REQUEST_WIDTH_FOR_HEIGHT : GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH
            },
            { widget, orientation, forSize, minimum, natural, minimumBaseline, naturalBaseline in
                minimumBaseline?.pointee = -1
                naturalBaseline?.pointee = -1
                GTKLazySlice.of(widget)?.measure(orientation, forSize, minimum, natural)
            },
            { widget, width, height, _ in GTKLazySlice.of(widget)?.allocate(Int(width), Int(height)) })!)

        let me = Unmanaged.passUnretained(self).toOpaque()
        gtkKeepListAtItsOffset(list, axis, isWhole: false)
        // The keyboard focus moved to a row out of view, for example.
        g_signal_connect_data(gpointer(inner), "value-changed", unsafeBitCast({ _, data in
            Unmanaged<GTKLazySlice>.fromOpaque(data!).takeUnretainedValue().listScrolled()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self), me, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(gpointer(box), "map", unsafeBitCast({ _, data in
            Unmanaged<GTKLazySlice>.fromOpaque(data!).takeUnretainedValue().attach()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self), me, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(gpointer(box), "unmap", unsafeBitCast({ _, data in
            Unmanaged<GTKLazySlice>.fromOpaque(data!).takeUnretainedValue().detach()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self), me, nil, GConnectFlags(rawValue: 0))
    }

    /// Follow the ScrollView around the box that scrolls along its axis.
    private func attach() {
        guard outer == nil else { return }
        isAlone = false
        defer {
            isAlone = outer == nil
            if isAlone { gtk_widget_queue_allocate(box) }
        }
        var parent = gtk_widget_get_parent(box)
        while let widget = parent {
            parent = gtk_widget_get_parent(widget)
            guard gtkTypeName(widget) == "GtkScrolledWindow" else { continue }
            var policies = (GTK_POLICY_NEVER, GTK_POLICY_NEVER)
            gtk_scrolled_window_get_policy(OpaquePointer(widget), &policies.0, &policies.1)
            // EXTERNAL: a frame that clips its content.
            guard (horizontal ? policies.0 : policies.1) == GTK_POLICY_AUTOMATIC else { continue }
            let adjustment = horizontal ? gtk_scrolled_window_get_hadjustment(OpaquePointer(widget))
                                        : gtk_scrolled_window_get_vadjustment(OpaquePointer(widget))
            guard let adjustment else { return }
            viewport = gtk_scrolled_window_get_child(OpaquePointer(widget))
            outer = adjustment
            g_object_ref(gpointer(adjustment))
            outerHandler = g_signal_connect_data(gpointer(adjustment), "value-changed", unsafeBitCast({ _, data in
                Unmanaged<GTKLazySlice>.fromOpaque(data!).takeUnretainedValue().scrolled()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
            gtk_widget_queue_allocate(box)
            return
        }
    }

    private func detach() {
        isAlone = false
        guard let outer else { return }
        g_signal_handler_disconnect(gpointer(outer), outerHandler)
        g_object_unref(gpointer(outer))
        self.outer = nil
        viewport = nil
    }

    private func gtkTypeName(_ widget: Widget) -> String {
        String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    }

    private var axis: GtkOrientation { horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL }

    private func measure(_ orientation: GtkOrientation, _ forSize: gint,
                         _ minimum: UnsafeMutablePointer<gint>?, _ natural: UnsafeMutablePointer<gint>?) {
        var least: gint = 0, liked: gint = 0
        var across = forSize
        if orientation == axis, across < 0 {
            // As long as it is at the width it likes.
            gtk_widget_measure(list, horizontal ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL,
                               -1, &least, &across, nil, nil)
        }
        gtk_swift_list_measure(list, orientation, across, &least, &liked)
        // As long as all its rows.
        minimum?.pointee = orientation == axis ? max(least, liked) : least
        natural?.pointee = max(least, liked)
    }

    /// Where the box last was: its length, its place in the viewport, the
    /// viewport's length, and the ScrollView's offset at the time.
    private var last: (length: Int, position: Int, page: Int, offset: Double)?

    /// The ScrollView has a new offset. Scroll the list now, for it to build
    /// its rows before the layout: during it, that would ask for another.
    private func scrolled() {
        if let last, let outer {
            let position = last.position - Int((gtk_adjustment_get_value(outer) - last.offset).rounded())
            scrollList(to: part(length: last.length, position: position, page: last.page), of: last.length)
        }
        gtk_widget_queue_allocate(box)
    }

    /// The part of the box in the viewport. Out of view, that is a pixel at
    /// the nearest end.
    private func part(length: Int, position: Int, page: Int) -> (start: Int, size: Int) {
        let start = min(max(0, -position), length)
        let size = min(length, max(start, page - position)) - start
        return size > 0 ? (start, size) : (min(start, max(0, length - 1)), min(length, 1))
    }

    private func scrollList(to part: (start: Int, size: Int), of length: Int) {
        placing = true
        lastStart = Double(part.start)
        let page = Double(part.size)
        gtk_adjustment_configure(inner, lastStart, 0, Double(length), page * 0.1, page * 0.9, page)
        placing = false
    }

    private func allocate(_ width: Int, _ height: Int) {
        let length = horizontal ? width : height
        // Before it is on screen, a pixel: the list builds next to nothing.
        var shown = (start: 0, size: isAlone ? length : min(length, 1))
        last = nil
        if let viewport, let outer, let position = position(in: viewport) {
            let page = Int(horizontal ? gtk_widget_get_width(viewport) : gtk_widget_get_height(viewport))
            shown = part(length: length, position: position, page: page)
            last = (length, position, page, gtk_adjustment_get_value(outer))
        }
        scrollList(to: shown, of: length)
        // The list scrolls itself in here: scrollTo, or rows above the ones in
        // view that turn out longer or shorter than it had estimated.
        placing = true
        if horizontal {
            gtk_swift_allocate_child(list, gint(shown.start), 0, gint(shown.size), gint(height), -1)
        } else {
            gtk_swift_allocate_child(list, 0, gint(shown.start), gint(width), gint(shown.size), -1)
        }
        placing = false
        ahead = 0
        let moved = gtk_adjustment_get_value(inner) - lastStart
        if last != nil, shown.size > 1, abs(moved) >= 1 { follow(moved) }
    }

    /// Where the box starts in `viewport`, as scrolled now.
    private func position(in viewport: Widget) -> Int? {
        var origin = graphene_point_t(x: 0, y: 0), point = graphene_point_t()
        guard gtk_widget_compute_point(box, viewport, &origin, &point) != 0 else { return nil }
        return Int((horizontal ? point.x : point.y).rounded())
    }

    private func listScrolled() {
        guard !placing else { return }
        follow(gtk_adjustment_get_value(inner) - lastStart)
    }

    /// Have the ScrollView scroll as far as the list has. Not at once: this can
    /// be during its layout.
    private func follow(_ distance: Double) {
        ahead = distance
        guard following == 0, distance != 0 else { return }
        following = g_idle_add_full(G_PRIORITY_HIGH, { data in
            let slice = Unmanaged<GTKLazySlice>.fromOpaque(data!).takeUnretainedValue()
            slice.following = 0
            if let outer = slice.outer, slice.ahead != 0 {
                gtk_adjustment_set_value(outer, gtk_adjustment_get_value(outer) + slice.ahead)
            }
            slice.ahead = 0
            return 0
        }, Unmanaged.passUnretained(self).toOpaque(), nil)
    }
}
