import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation

// MARK: - TimelineView (docs/proposals/timeline-view.md)
//
// A TimelineView has a host of its own, like a view with state. At each entry
// of its schedule only that host rebuilds, in place where it can: the views
// around it aren't touched.

/// Where timelines get the time from. Tests put their own in.
enum GTKTimelineClock {
    static var now: () -> Date = { Date() }

    /// When the frame being drawn started.
    static var frameTime: (_ frameClock: OpaquePointer) -> Date = { frameClock in
        // GTK's frame time has no date. Both clocks are read for each frame:
        // the distance between them changes while the computer sleeps, and
        // when its clock is set.
        let age = g_get_monotonic_time() - gdk_frame_clock_get_frame_time(frameClock)
        return Date().addingTimeInterval(-Double(age) / 1_000_000)
    }
}

/// A TimelineView's schedule, the entry it shows, and what brings the next
/// one: GTK's frame clock for `.animation`, a timer for any other schedule.
/// Both stop while the view isn't on screen, or its window is minimized.
///
/// Its parent's rebuild makes a new host for the view. This one is kept by the
/// view's identity (`GTKLifecycle.timeline`) and moves on to that host.
final class GTKTimeline {
    /// The date of the entry shown now.
    private(set) var date: Date
    /// When the timeline started, which a schedule's entries count from.
    private let start: Date
    /// The schedule, if it's `.animation`.
    private var animation: AnimationTimelineSchedule?
    /// Any other schedule, as last taken, and whether it has no entries.
    private var schedule: Any?
    private var isEmpty = false
    /// The entry for a date, and the date of the next one. Any other schedule.
    private var entry: (Date) -> (current: Date, next: Date?) = { ($0, nil) }
    private var renderContent: (Date) -> OpaquePointer = { _ in fatalError("no view") }
    private var describeContent: (Date) -> GTK4DescriptorNode = { _ in fatalError("no view") }

    /// Holds this through its build closure.
    private weak var host: GTKViewHost?
    /// Went off screen and hasn't updated since. Its next frame shows at once.
    private var wasHidden = false
    /// The full rebuild that took it off screen, if one did.
    private var rebuildThatHidIt: Int?
    private var tickCallback: guint = 0
    private var timer: guint = 0
    /// While the view is mapped.
    private var window: GTKSuspendedWindow?

    /// A timer waits this long at most, then looks at the time again. Timers
    /// don't count the time the computer sleeps, nor notice its clock being
    /// set; and an entry may be too far away for one.
    private static let longestWait: TimeInterval = 10

    init<Schedule, Content>(_ view: TimelineView<Schedule, Content>) {
        start = GTKTimelineClock.now()
        date = start
        take(view)
    }

    deinit { stopTimer() }

    /// Show `view` from now on: a new copy, with new values in its content
    /// and maybe another schedule. The entry stays, unless another is due.
    func take<Schedule, Content>(_ view: TimelineView<Schedule, Content>) {
        renderContent = { date in gtkRenderView(gtkTrackOwnReads { view.makeContent(at: date) }) }
        describeContent = { date in gtkDescribeView(gtkTrackOwnReads { view.makeContent(at: date) }) }

        let now = GTKTimelineClock.now()
        if let animation = view.schedule as? AnimationTimelineSchedule {
            let isResumed = self.animation?.paused == true && !animation.paused
            self.animation = animation
            if isResumed { date = now }
            return
        }
        // The same schedule goes on where it is: a cursor walks its entries
        // only once, and some sequences can't be walked again.
        if let schedule, gtkIsSameSchedule(schedule, view.schedule) {
            date = entry(now).current
            return
        }
        schedule = view.schedule
        if view.schedule is PeriodicTimelineSchedule || view.schedule is EveryMinuteTimelineSchedule {
            // Their entries are on a grid, so any date gives its entry
            // directly: no walk over the ones missed while hidden or asleep.
            entry = { now in timelineEntry(view.schedule, start: now, now: now) }
        } else {
            var cursor = TimelineEntryCursor(view.schedule, start: start)
            // At the earliest date it gives its first entry, or that date if
            // it has none. Then the view shows one date for good.
            let wasEmpty = isEmpty
            isEmpty = cursor.advance(to: .distantPast).current == .distantPast
            let shown = wasEmpty ? date : now
            entry = isEmpty ? { _ in (shown, nil) } : { now in cursor.advance(to: now) }
        }
        date = entry(now).current
    }

    func render() -> OpaquePointer { renderContent(date) }
    func describe() -> GTK4DescriptorNode { describeContent(date) }

    // MARK: Updates

    /// Update `host` from now on, while its container is on screen.
    func drive(_ host: GTKViewHost) {
        stop()
        window = nil
        // A parent's full rebuild removes the old host before it makes this
        // one. The view stays on screen.
        if rebuildThatHidIt == GTKViewHost.widgetRebuildCount { wasHidden = false }
        rebuildThatHidIt = nil
        self.host = host
        let onMap: @convention(c) (gpointer?, gpointer?) -> Void = { widget, timeline in
            let timeline = Unmanaged<GTKTimeline>.fromOpaque(timeline!).takeUnretainedValue()
            if timeline.isDriving(widget) { timeline.appear() }
        }
        let onUnmap: @convention(c) (gpointer?, gpointer?) -> Void = { widget, timeline in
            let timeline = Unmanaged<GTKTimeline>.fromOpaque(timeline!).takeUnretainedValue()
            if timeline.isDriving(widget) {
                timeline.window = nil
                timeline.hide()
            }
        }
        for (signal, handler) in [("map", onMap), ("unmap", onUnmap)] {
            g_signal_connect_data(
                gpointer(host.container), signal, unsafeBitCast(handler, to: GCallback.self),
                Unmanaged.passRetained(self).toOpaque(),
                { timeline, _ in Unmanaged<GTKTimeline>.fromOpaque(timeline!).release() },
                GConnectFlags(rawValue: 0))
        }
    }

    /// The parent was updated in place: show its new copy of the view, in the
    /// same host.
    func replace<Schedule, Content>(with view: TimelineView<Schedule, Content>) {
        take(view)
        guard let host else { return }
        // A new environment, color or font around it rebuilds the parent, so
        // the host's are still right.
        host.contentReplaced(environment: host.capturedEnvironment, hasNewLook: false)
        if gtk_widget_get_mapped(host.container) != 0 { run() }
    }

    /// False for a container that this timeline has moved on from.
    func isDriving(_ widget: gpointer?) -> Bool {
        host.map { gpointer($0.container) == widget } ?? false
    }

    /// The view was mapped. GTK keeps a minimized window mapped, but says that
    /// it is suspended, as it also can when it is covered.
    private func appear() {
        window = host.flatMap { host in
            GTKSuspendedWindow(around: host.container) { [weak self] isSuspended in
                if isSuspended { self?.hide() } else { self?.run() }
            }
        }
        run()
    }

    private func run() {
        stop()
        if window?.isSuspended == true {
            wasHidden = true // also if it has never been shown
            return
        }
        guard let animation else { return showDueEntry() }
        guard !animation.paused, let host else { return }
        tickCallback = gtk_widget_add_tick_callback(host.container, { widget, frameClock, timeline in
            let timeline = Unmanaged<GTKTimeline>.fromOpaque(timeline!).takeUnretainedValue()
            guard let frameClock, timeline.isDriving(widget.map { gpointer($0) }) else { return 0 } // G_SOURCE_REMOVE
            timeline.frame(at: GTKTimelineClock.frameTime(frameClock))
            return 1 // G_SOURCE_CONTINUE
        }, Unmanaged.passRetained(self).toOpaque(), { timeline in
            Unmanaged<GTKTimeline>.fromOpaque(timeline!).release()
        })
    }

    private func hide() {
        stop()
        guard !wasHidden else { return }
        wasHidden = true
        rebuildThatHidIt = GTKViewHost.fullRebuildDepth > 0 ? GTKViewHost.widgetRebuildCount : nil
    }

    private func stop() {
        stopTimer()
        if tickCallback != 0, let host, host.isAlive {
            gtk_widget_remove_tick_callback(host.container, tickCallback)
        }
        tickCallback = 0
    }

    private func stopTimer() {
        if timer != 0 { g_source_remove(timer) }
        timer = 0
    }

    /// `.animation`: a frame is being drawn.
    private func frame(at time: Date) {
        var lastUpdate: Date? = date
        if time < date {
            // GTK smooths frame times, so a frame can start a little before
            // the date shown last. Much before, the clock was set back.
            guard date.timeIntervalSince(time) > 1 else { return }
            lastUpdate = nil
        }
        if wasHidden { lastUpdate = nil }
        guard animation?.shouldUpdate(at: time, lastUpdate: lastUpdate) == true else { return }
        wasHidden = false
        show(time)
    }

    /// Any other schedule: show the entry for this moment, if it isn't shown
    /// yet, and wait for the next one.
    private func showDueEntry() {
        let (current, next) = entry(GTKTimelineClock.now())
        show(current)
        // What it shows may have hidden or closed the view meanwhile, or
        // updated it once more.
        guard let next, timer == 0, let host, host.isAlive,
              gtk_widget_get_mapped(host.container) != 0, window?.isSuspended != true else { return }
        // From the time it is now: the update took some, too.
        let wait = min(max(next.timeIntervalSince(GTKTimelineClock.now()), 0), Self.longestWait)
        timer = g_timeout_add(max(guint((wait * 1000).rounded(.up)), 1), { timeline in
            let timeline = Unmanaged<GTKTimeline>.fromOpaque(timeline!).takeUnretainedValue()
            timeline.timer = 0
            timeline.showDueEntry()
            return 0 // G_SOURCE_REMOVE
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func show(_ date: Date) {
        guard date != self.date else { return }
        self.date = date
        host?.showReplacedContent()
    }
}

/// Tells when the window around a widget is suspended, and when it isn't any
/// more, for as long as this is kept.
final class GTKSuspendedWindow {
    /// Tests can't minimize a window, and put their own in.
    static var isSuspended: (UnsafeMutablePointer<GtkWindow>) -> Bool = { gtk_window_is_suspended($0) != 0 }

    /// Weak: the window holds the view, which holds this.
    private let window = UnsafeMutablePointer<GWeakRef>.allocate(capacity: 1)
    private let changed: (Bool) -> Void
    private var handler: gulong = 0

    var isSuspended: Bool {
        guard let window = g_weak_ref_get(window) else { return true }
        defer { g_object_unref(window) }
        return Self.isSuspended(window.assumingMemoryBound(to: GtkWindow.self))
    }

    init?(around widget: UnsafeMutablePointer<GtkWidget>, changed: @escaping (Bool) -> Void) {
        guard let window = gtk_widget_get_ancestor(widget, gtk_window_get_type()) else { return nil }
        self.changed = changed
        g_weak_ref_init(self.window, gpointer(window))
        let onChange: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, data in
            let this = Unmanaged<GTKSuspendedWindow>.fromOpaque(data!).takeUnretainedValue()
            this.changed(this.isSuspended)
        }
        handler = g_signal_connect_data(
            gpointer(window), "notify::suspended", unsafeBitCast(onChange, to: GCallback.self),
            Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
    }

    deinit {
        if let window = g_weak_ref_get(window) {
            g_signal_handler_disconnect(window, handler)
            g_object_unref(window)
        }
        g_weak_ref_clear(window)
        window.deallocate()
    }
}

extension TimelineView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkCreateWidget() -> OpaquePointer {
        let parent = gtkCurrentPassLifecycle()
        let lifecycle = parent?.adoptChild(self)
        // Two timelines claim one identity: only the first one is kept.
        let isKept = parent.map {
            $0.recorder.timesRecorded(ViewIdentity(path: currentViewPath, type: Self.self)) == 1
        } ?? true
        let timeline: GTKTimeline
        if isKept, let kept = lifecycle?.timeline {
            kept.take(self)
            timeline = kept
        } else {
            timeline = GTKTimeline(self)
        }

        let host = GTKViewHost(buildBody: gtkWithStackAndColorAround { timeline.render() }, lifecycle: lifecycle)
        host.tracksOwnReads = true
        host.describeBody = { timeline.describe() }
        if isKept { host.lifecycle.timeline = timeline }
        gtkMarkHostedNodeKind(host.container, kind: .timeline)
        host.joinHostAround()
        timeline.drive(host)
        return gtkBuildNewHost(host)
    }

    /// The view itself, for the timeline that shows it. What it shows isn't
    /// described: that belongs to the timeline's own host.
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        var node = GTK4DescriptorNode(
            kind: .timeline, typeName: "TimelineView",
            props: .timeline(GTK4TimelineDescriptor { $0.replace(with: self) }))
        node.hostType = ObjectIdentifier(Self.self)
        // In a child with a host of its own, this is a copy with the child's
        // initial state, so it can't be handed over: the child rebuilds.
        node.isEnoughOnlyDuringDrag = GTKDescribing.isInsideOtherHost
        return node
    }
}

/// Whether `new` gives the same entries as `old`, as far as their values tell:
/// two values that can't be compared count as different.
func gtkIsSameSchedule(_ old: Any, _ new: Any) -> Bool {
    func isEqual<T: Equatable>(_ old: T, _ new: Any) -> Bool { old == new as? T }
    guard type(of: old) == type(of: new) else { return false }
    if let old = old as? any Equatable { return isEqual(old, new) }
    let (olds, news) = (Mirror(reflecting: old), Mirror(reflecting: new))
    if olds.displayStyle == .class { return (old as AnyObject) === (new as AnyObject) }
    // Most schedules are structs that aren't Equatable: by their properties.
    guard olds.displayStyle == .struct, olds.children.count == news.children.count else { return false }
    return zip(olds.children, news.children).allSatisfy { gtkIsSameSchedule($0.value, $1.value) }
}

/// Hand `descriptor`'s view to the timeline whose host is at `slotID`.
func gtkSetTimelineContent(slotID: Int, timeline descriptor: GTK4TimelineDescriptor) -> Bool {
    // In a stateful child: it keeps what it shows until its own rebuild.
    if slotID == GTKButtonBox.foreignSlotID { return true }
    guard let widget = gtkWidgetFromSlotID(slotID),
          let timeline = GTKViewHost.owner(ofContainer: widget)?.lifecycle.timeline,
          timeline.isDriving(gpointer(widget)) else { return false }
    descriptor.replace(timeline)
    return true
}
