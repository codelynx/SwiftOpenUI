import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation
#if canImport(Observation)
import Observation
#endif

/// Thread-local key for the ViewHost currently performing a rebuild.
private var rebuildingViewHostKey: pthread_key_t = {
    var key: pthread_key_t = 0
    pthread_key_create(&key, nil)
    return key
}()

/// A host's view identities and lifecycle actions across its passes
/// (#173). It outlives the host when the host belongs to a parent's pass:
/// a parent's full rebuild destroys and recreates its stateful children's
/// hosts, and the new host takes over the old one's lifecycle, so its views
/// don't appear again.
final class GTKLifecycle {
    /// Replaced when the views' appearance ends but their state stays
    /// (`endAppearance()`), so the next pass sees every view as new.
    private(set) var recorder = ViewPassRecorder()
    let appearance = ViewAppearanceTracker()
    /// UI-only widget state kept across passes (#175).
    let restorable = RestorableStateStore()
    /// This view's own @State / @StateObject, carried across its parent's
    /// rebuilds (RFC #37). Used when this lifecycle belongs to a stateful
    /// child.
    let childState = ChildStateSlot()
    /// What the presenting views rendered in this host's passes have open
    /// (#230), until the view goes: its sheet, cover or dialog then closes.
    var presentations: [ViewIdentity: GTKPresentationState] = [:]
    /// For a GeometryReader's content: the size it was last built for.
    var geometrySize: GeometrySize?
    /// Lifecycles of the stateful children rendered in this host's passes.
    var children: [ViewIdentity: GTKLifecycle] = [:]
    /// For a view split into its container's content (`gtkBody(of:)`): the
    /// view rendered in the last pass, for describing it.
    private(set) var splitView: (any View)?
    /// For a lazy row (#198): how many of its widgets are mapped, and
    /// whether its views' appearance ended when it scrolled out of view.
    var mappedRowWidgets = 0
    var appearanceEnded = false
    /// The lazy row this lifecycle's views are in (#218, #219): the row's
    /// own, inherited by the stateful children rendered in it. Their
    /// passes' actions go through it, so the row's views appear and
    /// disappear with the row. Nil outside a lazy row.
    var rowAppearance: GTKRowAppearance?
    /// The rows of the lazy containers rendered in this host's passes, by
    /// the container's identity (#192).
    private var lazyContainers: [ViewIdentity: GTKLazyRows] = [:]

    /// The rows of the lazy container being rendered now, in this
    /// lifecycle's pass; nil outside it. The container records an identity
    /// of its own at its path, so its rows go when it disappears.
    func lazyRows() -> GTKLazyRows? {
        guard let identity = recorder.record(GTKLazyContainerMarker.self) else { return nil }
        if let existing = lazyContainers[identity] { return existing }
        let created = GTKLazyRows()
        lazyContainers[identity] = created
        return created
    }

    private func lifecycle(for identity: ViewIdentity) -> GTKLifecycle {
        if let existing = children[identity] { return existing }
        let created = GTKLifecycle()
        created.rowAppearance = rowAppearance
        children[identity] = created
        return created
    }

    /// The lifecycle for the stateful child `view` at the current path, with
    /// its state restored from the child this pass replaces (RFC #37); nil
    /// outside this host's pass. A second child claiming the same identity
    /// in one pass restores nothing.
    func adoptChild<V: View>(_ view: V) -> GTKLifecycle? {
        guard let identity = recorder.record(V.self) else { return nil }
        let child = lifecycle(for: identity)
        if recorder.timesRecorded(identity) == 1 {
            child.childState.adopt(view)
        }
        return child
    }

    /// `adoptChild`, for a view split into its container's content.
    func adoptSplitChild<V: View>(_ view: V) {
        guard let child = adoptChild(view) else { return }
        // Two views claim the identity: which one is described isn't known.
        let isOnlyOne = recorder.timesRecorded(ViewIdentity(path: currentViewPath, type: V.self)) == 1
        child.splitView = isOnlyOne ? view : nil
    }

    /// Run a pass's actions: from the main loop once the pass's widgets
    /// are in place, or, in a lazy row, as the row's appearance decides.
    func deliver(_ actions: ViewAppearanceActions) {
        if let rowAppearance {
            rowAppearance.deliver(actions)
        } else {
            gtkRunAppearanceActionsOnIdle(actions)
        }
    }

    /// Finish a pass: this host's actions, plus every view of a stateful
    /// child that went away.
    func commit(_ result: ViewPassResult) -> ViewAppearanceActions {
        restorable.commit(result)
        // By what is present, not by what disappeared: a scrolled-out row's
        // recorder starts over (`endAppearance()`).
        for identity in Array(presentations.keys) where !result.present.contains(identity) {
            presentations.removeValue(forKey: identity)?.presenterGone()
        }
        // Two children claimed one identity: neither restores next time.
        for identity in result.collisions {
            children[identity]?.childState.reset()
        }
        var actions = appearance.commit(result)
        for identity in result.disappeared {
            if let gone = children.removeValue(forKey: identity) {
                actions.disappear += gone.teardown().disappear
            }
            if let gone = lazyContainers.removeValue(forKey: identity) {
                actions.disappear += gone.teardown().disappear
            }
        }
        return actions
    }

    /// Close what the views of this host and of those inside it have open.
    func closePresentations() {
        for child in children.values { child.closePresentations() }
        for container in lazyContainers.values { container.closePresentations() }
        for presentation in presentations.values { presentation.closeWindows() }
    }

    /// Everything in this host and its stateful children disappears, but
    /// keeps its state: a lazy row scrolled out of view (#198). The next
    /// pass sees every view as new, so they appear again. State, restorable
    /// state and the children's lifecycles stay.
    func endAppearance() -> ViewAppearanceActions {
        var actions = appearance.teardown()
        recorder = ViewPassRecorder()
        for child in children.values {
            actions.disappear += child.endAppearance().disappear
        }
        for container in lazyContainers.values {
            actions.disappear += container.endAppearance().disappear
        }
        return actions
    }

    /// Everything in this host and its stateful children disappears.
    func teardown() -> ViewAppearanceActions {
        restorable.removeAll()
        presentations.values.forEach { $0.presenterGone() }
        presentations = [:]
        var actions = appearance.teardown()
        for child in children.values {
            actions.disappear += child.teardown().disappear
        }
        children = [:]
        for container in lazyContainers.values {
            actions.disappear += container.teardown().disappear
        }
        lazyContainers = [:]
        return actions
    }
}

/// The type a lazy container records its identity with.
private enum GTKLazyContainerMarker {}

/// A lazy container's rows across its parent's passes (#192).
///
/// A lazy row is built when it scrolls into view, after the parent's pass
/// has finished. Each row gets a lifecycle of its own, like a small host: a
/// row's build is a pass of that lifecycle, so the stateful views in the
/// row restore their state by identity, relative to the row. A row is
/// identified as it would be in an eager container: `.element(id)` for a
/// data row, `.child(index)` for a plain child. So its state follows its
/// data when rows are inserted or reordered.
///
/// Each render of the container (a parent pass) starts a generation:
/// rows whose path the new data no longer has are dropped, and rows not
/// built yet are kept while the container exists.
final class GTKLazyRows {
    private var rows: [ViewPath: GTKLifecycle] = [:]
    /// The row index that claimed each path in this generation.
    private var claims: [ViewPath: Int] = [:]

    /// Start a generation: the container now has the rows at `present`.
    func beginGeneration(rows present: [ViewPath]) -> ViewAppearanceActions {
        claims = [:]
        let keep = Set(present)
        var actions = gtkNoAppearanceActions()
        for path in rows.keys where !keep.contains(path) {
            if let gone = rows.removeValue(forKey: path) {
                actions.disappear += gone.rowAppearance?.close(gone.teardown()) ?? []
            }
        }
        return actions
    }

    /// The lifecycle of row `index` at `path`, or nil when another row of
    /// this generation already claimed the path (duplicate data ids): that
    /// row is built as before, with no state carried.
    func row(at path: ViewPath, index: Int) -> GTKLifecycle? {
        if let owner = claims[path], owner != index { return nil }
        claims[path] = index
        if let existing = rows[path] { return existing }
        let created = GTKLifecycle()
        created.rowAppearance = GTKRowAppearance(row: created)
        rows[path] = created
        return created
    }

    func closePresentations() { rows.values.forEach { $0.closePresentations() } }

    func teardown() -> ViewAppearanceActions {
        var actions = gtkNoAppearanceActions()
        for row in rows.values {
            actions.disappear += row.rowAppearance?.close(row.teardown()) ?? []
        }
        rows = [:]
        claims = [:]
        return actions
    }

    /// The container's rows disappear but keep their state (#198).
    func endAppearance() -> ViewAppearanceActions {
        var actions = gtkNoAppearanceActions()
        for row in rows.values where !row.appearanceEnded {
            row.appearanceEnded = true
            actions.disappear += row.rowAppearance?.close(row.endAppearance()) ?? []
        }
        return actions
    }
}

/// Watch `widget`, a lazy row's widget, for the row scrolling out of view
/// and back (#198). Its row's `GTKRowAppearance` decides, once the main
/// loop is idle, whether the row is shown.
///
/// A row's widget is mapped while the row is in view. GtkListView binds and
/// unbinds list items far more often than rows scroll in and out, so
/// mapping is the signal, not binding.
///
/// An unmap during a host's full rebuild is usually the list being
/// replaced: the new list binds the row on its first layout, which may come
/// after the next idle. So that row is checked after the next frame is
/// painted, not on the next idle.
func gtkWatchLazyRowWidget(_ widget: UnsafeMutablePointer<GtkWidget>, row: GTKLifecycle) {
    let watch = Unmanaged.passRetained(GTKLazyRowWatch(row: row, widget: widget)).toOpaque()
    let release: GClosureNotify = { userData, _ in
        Unmanaged<GTKLazyRowWatch>.fromOpaque(userData!).release()
    }
    let onMap: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
        Unmanaged<GTKLazyRowWatch>.fromOpaque(userData!).takeUnretainedValue().mapped()
    }
    let onUnmap: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
        Unmanaged<GTKLazyRowWatch>.fromOpaque(userData!).takeUnretainedValue().unmapped()
    }
    let onDestroy: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
        Unmanaged<GTKLazyRowWatch>.fromOpaque(userData!).takeUnretainedValue().destroyed()
    }
    for (signal, handler) in [("map", onMap), ("unmap", onUnmap), ("destroy", onDestroy)] {
        let retained = Unmanaged.passRetained(Unmanaged<GTKLazyRowWatch>.fromOpaque(watch).takeUnretainedValue()).toOpaque()
        g_signal_connect_data(gpointer(widget), signal, unsafeBitCast(handler, to: GCallback.self),
                              retained, release, GConnectFlags(rawValue: 0))
    }
    Unmanaged<GTKLazyRowWatch>.fromOpaque(watch).release()
    if gtk_widget_get_mapped(widget) != 0 { row.mappedRowWidgets += 1 }
    row.rowAppearance?.scheduleCheck()
}

private final class GTKLazyRowWatch {
    let row: GTKLifecycle
    /// Unowned: the signal handlers holding this go with the widget.
    let widget: UnsafeMutablePointer<GtkWidget>

    init(row: GTKLifecycle, widget: UnsafeMutablePointer<GtkWidget>) {
        self.row = row
        self.widget = widget
    }

    func mapped() {
        row.mappedRowWidgets += 1
        row.rowAppearance?.scheduleCheck()
    }

    func unmapped() {
        row.mappedRowWidgets = max(0, row.mappedRowWidgets - 1)
        guard row.mappedRowWidgets == 0 else { return }
        // A frame comes only while the window is mapped.
        if GTKViewHost.fullRebuildDepth > 0, let clock = gtk_widget_get_frame_clock(widget),
           let root = gtk_widget_get_root(widget),
           gtk_widget_get_mapped(UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)) != 0 {
            row.rowAppearance?.scheduleCheckAfterPaint(of: clock)
        } else {
            row.rowAppearance?.scheduleCheck()
        }
    }

    func destroyed() {
        row.rowAppearance?.widgetDestroyed(widget)
    }
}

/// A view in a lazy row, for its appearance: the lifecycle whose pass
/// rendered it (the row's, or a stateful child's in it) and its path there.
/// A view's `.onAppear` and `.onDisappear` are recorded at the same path,
/// so they share a key.
struct GTKRowViewKey: Hashable {
    let lifecycle: ObjectIdentifier
    let path: ViewPath
}

/// One stretch of a lazy row's appearance, from the end of the last one
/// until the row is hidden, and which of the row's views appeared in it
/// (#285). Once it has ended, an `onAppear` rendered in it doesn't run.
final class GTKAppearanceEpoch {
    private(set) var ended = false
    /// The views that appeared in this stretch: their newest widget was
    /// mapped. A view's `onAppear` runs when it appears, and its
    /// `onDisappear` only if it did.
    private var appeared: Set<GTKRowViewKey> = []
    /// The newest widget of each view rendered in this stretch.
    private var newestWidgets: [GTKRowViewKey: GTKWidgetRef] = [:]
    /// `onAppear`s waiting for their view to appear.
    private var waiting: [GTKRowViewKey: [() -> Void]] = [:]
    /// `onAppear`s of the shown row waiting for the next idle.
    private var held: [GTKHeldAppear] = []

    /// The view at `key` was rendered as `widget`.
    func rendered(_ key: GTKRowViewKey, as widget: UnsafeMutablePointer<GtkWidget>) {
        guard !ended else { return }
        newestWidgets[key] = GTKWidgetRef(widget)
    }

    /// A widget of the view at `key` was mapped: if it is the view's
    /// newest, the view appeared.
    func mapped(_ widget: UnsafeMutablePointer<GtkWidget>, of key: GTKRowViewKey) {
        guard !ended else { return }
        if let newest = newestWidgets[key], newest.widget != widget { return }
        appear(key)
    }

    /// Whether the view at `key` appeared in this stretch.
    func hasAppeared(_ key: GTKRowViewKey) -> Bool {
        appeared.contains(key)
    }

    /// Run `fire` once the view at `key` has appeared: now if it has (or
    /// its newest widget is mapped now), else when it does.
    func whenAppeared(_ key: GTKRowViewKey, _ fire: @escaping () -> Void) {
        guard !ended else { return }
        if !appeared.contains(key), let newest = newestWidgets[key],
           gtk_widget_get_mapped(newest.widget) != 0 {
            appear(key)
        }
        if appeared.contains(key) {
            fire()
        } else {
            waiting[key, default: []].append(fire)
        }
    }

    private func appear(_ key: GTKRowViewKey) {
        guard appeared.insert(key).inserted else { return }
        waiting.removeValue(forKey: key)?.forEach { $0() }
    }

    /// Hold `appear` until it runs, or until the row stops being shown.
    func hold(_ appear: @escaping () -> Void) -> () -> Void {
        let once = GTKHeldAppear(appear)
        held.append(once)
        return once.run
    }

    /// The shown row is hidden or goes away: the `onAppear`s held for the
    /// next idle run now, before the `onDisappear`s. (Each runs only if its
    /// view appeared.)
    func runHeld() {
        let appears = held
        held = []
        appears.forEach { $0.run() }
    }

    /// The stretch ends. Which views appeared stays, for their
    /// `onDisappear`s.
    func end() {
        ended = true
        held = []
        waiting = [:]
        newestWidgets = [:]
    }
}

/// An `onAppear` that runs at most once.
private final class GTKHeldAppear {
    private var appear: (() -> Void)?
    init(_ appear: @escaping () -> Void) { self.appear = appear }
    func run() {
        guard let appear else { return }
        self.appear = nil
        appear()
    }
}

/// A widget, held.
final class GTKWidgetRef {
    let widget: UnsafeMutablePointer<GtkWidget>
    init(_ widget: UnsafeMutablePointer<GtkWidget>) {
        self.widget = widget
        g_object_ref(gpointer(widget))
    }
    deinit { g_object_unref(gpointer(widget)) }
}

/// A lazy row's appearance (#218, #219): its views' `onAppear` and
/// `onDisappear` run in pairs, with the row.
///
/// One debounced check, on the next idle after a row's widget is built,
/// mapped or unmapped, decides:
/// - shown: a widget of the row is mapped, and still is at the check. The
///   `onAppear`s its passes held run. A row whose views' appearance ended
///   (it scrolled out) and that is shown again without being bound again
///   is rendered again in place, and its pass makes its views appear.
/// - hidden: no widget of the row is mapped, and still none is at the
///   check. A shown row's views disappear, keeping their state
///   (`GTKLifecycle.endAppearance`). A row that wasn't shown (mapped and
///   unmapped before the check) drops the `onAppear`s it held, and its
///   views' `onDisappear`s don't run: they never appeared.
///
/// So an `onDisappear` runs only after its view's `onAppear`, and an
/// `onAppear` runs at most once until the next `onDisappear`. A pending
/// `onAppear` from an older build (waiting for its widget's map) is
/// cancelled when the row's appearance ends (`GTKAppearanceEpoch`).
///
/// Within a shown row, a view appears once its newest widget is mapped:
/// not one on a tab not selected, say (#173). The stretch records which
/// views appeared; a view's `onAppear` runs when it appears and its
/// `onDisappear` only if it did, whichever widget GTK maps or unmaps. A
/// view never on screen gets neither: not even if the row scrolls out
/// before the view's widget is mapped (#285).
final class GTKRowAppearance {
    /// Weak: a check on idle can outlive the row.
    private weak var row: GTKLifecycle?
    private(set) var shown = false
    /// The `onAppear`s of passes while the row isn't shown.
    private var pending: [() -> Void] = []
    private(set) var epoch = GTKAppearanceEpoch()
    private var checkScheduled = false
    /// Checks waiting for a frame to be painted: until then the row isn't
    /// hidden.
    private var awaitingPaint = 0
    /// The row's newest widget, and how to render the row again.
    private var widget: UnsafeMutablePointer<GtkWidget>?
    private var rerender: (() -> UnsafeMutablePointer<GtkWidget>?)?

    init(row: GTKLifecycle) {
        self.row = row
    }

    /// The row was rendered as `widget`; `rerender` renders it again.
    func rendered(_ widget: UnsafeMutablePointer<GtkWidget>,
                  rerender: @escaping () -> UnsafeMutablePointer<GtkWidget>?) {
        self.widget = widget
        self.rerender = rerender
    }

    func widgetDestroyed(_ destroyed: UnsafeMutablePointer<GtkWidget>) {
        if widget == destroyed { widget = nil }
    }

    /// Run a pass's actions of a view in this row.
    func deliver(_ actions: ViewAppearanceActions) {
        if shown {
            var later = actions
            later.appear = actions.appear.map { epoch.hold($0) }
            gtkRunAppearanceActionsOnIdle(later)
            return
        }
        // Not shown: the views haven't appeared, so none disappears; they
        // appear when the row is shown.
        pending += actions.appear
        scheduleCheck()
    }

    /// The row's views go away with it (`teardown`, or their appearance
    /// ended with an outer view's): the `onDisappear`s to run.
    func close(_ actions: ViewAppearanceActions) -> [() -> Void] {
        if shown { epoch.runHeld() }
        let disappear = shown ? actions.disappear : []
        endShown()
        return disappear
    }

    func scheduleCheck() {
        guard !checkScheduled else { return }
        checkScheduled = true
        gtkOnIdle { [self] in check() }
    }

    /// Check once `clock`'s next frame is painted (or a short timeout
    /// passed without one).
    func scheduleCheckAfterPaint(of clock: OpaquePointer) {
        awaitingPaint += 1
        let waiter = GTKAfterPaint(clock: clock) { [self] in
            awaitingPaint -= 1
            scheduleCheck()
        }
        waiter.start()
    }

    private func endShown() {
        shown = false
        pending = []
        epoch.end()
        epoch = GTKAppearanceEpoch()
    }

    private func check() {
        checkScheduled = false
        guard let row else { return }
        if row.mappedRowWidgets > 0 {
            guard !shown else { return }
            shown = true
            if row.appearanceEnded {
                renderAgain(row)
            } else {
                let appear = pending
                pending = []
                appear.forEach { $0() }
            }
            return
        }
        guard awaitingPaint == 0 else { return }
        let wasShown = shown
        if wasShown { epoch.runHeld() }
        endShown()
        guard !row.appearanceEnded else { return }
        row.appearanceEnded = true
        let disappear = row.endAppearance().disappear
        if wasShown { disappear.forEach { $0() } }
    }

    /// Shown again without being bound again: render the row again in
    /// place, so its pass makes its views appear. The pass sees every view
    /// as new: the row's appearance ended, and so does anything its
    /// stateful children's passes recorded since.
    private func renderAgain(_ row: GTKLifecycle) {
        _ = row.endAppearance()
        if let old = widget, let parent = gtk_widget_get_parent(old),
           g_type_check_instance_is_a(UnsafeMutableRawPointer(parent).assumingMemoryBound(to: GTypeInstance.self),
                                      gtk_box_get_type()) != 0,
           let new = rerender?() {
            // Insert first: the row stays mapped throughout.
            gtk_box_insert_child_after(boxPointer(parent), new, old)
            gtk_box_remove(boxPointer(parent), old)
            return
        }
        // No widget to replace: rebuild the hosts in the row, whose passes
        // make their views appear.
        guard let old = widget else { return }
        row.appearanceEnded = false
        for host in gtkOutermostHosts(in: old) {
            host.scheduleFullRebuild()
        }
    }
}

/// Runs `work` once: after a frame clock's next "after-paint", or after
/// `timeout` if no frame is painted by then (the window minimized or
/// hidden). Whichever comes first runs it; the other is cancelled.
private final class GTKAfterPaint {
    private let clock: gpointer
    private let work: () -> Void
    private var handler: gulong = 0
    private var timeoutSource: guint = 0
    /// Held from `start()` until it has run.
    private var keepAlive: GTKAfterPaint?

    init(clock: OpaquePointer, work: @escaping () -> Void) {
        self.clock = UnsafeMutableRawPointer(clock)
        self.work = work
        g_object_ref(self.clock)
    }

    deinit { g_object_unref(clock) }

    func start(timeout milliseconds: guint = 250) {
        keepAlive = self
        let me = Unmanaged.passUnretained(self).toOpaque()
        let onPaint: @convention(c) (gpointer?, gpointer?) -> Void = { _, userData in
            Unmanaged<GTKAfterPaint>.fromOpaque(userData!).takeUnretainedValue().finish(fromTimeout: false)
        }
        handler = g_signal_connect_data(clock, "after-paint", unsafeBitCast(onPaint, to: GCallback.self),
                                        me, nil, GConnectFlags(rawValue: 0))
        timeoutSource = g_timeout_add(milliseconds, { userData -> gboolean in
            Unmanaged<GTKAfterPaint>.fromOpaque(userData!).takeUnretainedValue().finish(fromTimeout: true)
            return 0 // G_SOURCE_REMOVE
        }, me)
        // Make sure a frame comes.
        gdk_frame_clock_request_phase(OpaquePointer(clock), GDK_FRAME_CLOCK_PHASE_PAINT)
    }

    private func finish(fromTimeout: Bool) {
        guard let me = keepAlive else { return }
        // A window that closed took its clock's handlers with it.
        if g_signal_handler_is_connected(clock, handler) != 0 { g_signal_handler_disconnect(clock, handler) }
        // A timeout source that ran is removed by returning G_SOURCE_REMOVE.
        if !fromTimeout { g_source_remove(timeoutSource) }
        work()
        _ = me
        keepAlive = nil
    }
}

/// The hosts whose containers are in `widget`, not counting those inside
/// another of them.
private func gtkOutermostHosts(in widget: UnsafeMutablePointer<GtkWidget>) -> [GTKViewHost] {
    if let host = GTKViewHost.owner(ofContainer: widget) { return [host] }
    var hosts: [GTKViewHost] = []
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        hosts += gtkOutermostHosts(in: c)
        child = gtk_widget_get_next_sibling(c)
    }
    return hosts
}

/// Run `work` from the main loop when it is idle.
private func gtkOnIdle(_ work: @escaping () -> Void) {
    let box = Unmanaged.passRetained(ClosureBox(work)).toOpaque()
    g_idle_add({ userData -> gboolean in
        Unmanaged<ClosureBox>.fromOpaque(userData!).takeRetainedValue().closure()
        return 0 // G_SOURCE_REMOVE
    }, box)
}

/// No actions. (`ViewAppearanceActions` has no public initializer; a new
/// tracker has nothing to tear down.)
private func gtkNoAppearanceActions() -> ViewAppearanceActions {
    ViewAppearanceTracker().teardown()
}

/// The lazy rows being built, innermost last, each with the host that was
/// rebuilding when it started. Render thread only.
private var gtkLazyRowStack: [(row: GTKLifecycle, host: GTKViewHost?)] = []

/// The lifecycle of the lazy row being built, if any.
func gtkCurrentLazyRow() -> GTKLifecycle? { gtkLazyRowStack.last?.row }

/// The lifecycle of the innermost pass in progress: a lazy row's, while it
/// builds (even during a host's pass, #218), else the rebuilding host's
/// (also a stateful child's host inside a row being built). For what a
/// view keeps by identity: its recorder, appearance and restorable state.
/// What needs the host itself (a container to anchor to) keeps using
/// `GTKViewHost.getCurrentRebuilding()`.
func gtkCurrentPassLifecycle() -> GTKLifecycle? {
    let host = GTKViewHost.getCurrentRebuilding()
    if let building = gtkLazyRowStack.last, building.host === host { return building.row }
    return host?.lifecycle ?? gtkCurrentLazyRow()
}

/// Build a lazy row as a pass of its lifecycle.
func gtkBuildLazyRow(_ row: GTKLifecycle, _ build: () -> OpaquePointer) -> OpaquePointer {
    // A row built after its appearance ended appears in this build (#198).
    row.appearanceEnded = false
    row.recorder.beginPass()
    gtkLazyRowStack.append((row, GTKViewHost.getCurrentRebuilding()))
    let widget = build()
    gtkLazyRowStack.removeLast()
    row.deliver(row.commit(row.recorder.endPass()))
    return widget
}

/// The rows of a lazy container rendered now: in the pass of the current
/// host, or of the lazy row being built (a lazy container in a lazy row).
func gtkCurrentLazyRows() -> GTKLazyRows? {
    gtkCurrentPassLifecycle()?.lazyRows()
}

/// Run `actions` from the main loop, after the current build has finished
/// and its widgets are in place.
func gtkRunAppearanceActionsOnIdle(_ actions: ViewAppearanceActions) {
    guard !actions.isEmpty else { return }
    let retained = Unmanaged.passRetained(AppearanceActionsBox(actions)).toOpaque()
    g_idle_add({ userData -> gboolean in
        Unmanaged<AppearanceActionsBox>.fromOpaque(userData!).takeRetainedValue().actions.run()
        return 0 // G_SOURCE_REMOVE
    }, retained)
}

private final class AppearanceActionsBox {
    let actions: ViewAppearanceActions
    init(_ actions: ViewAppearanceActions) { self.actions = actions }
}

// MARK: - Whose @Observable reads are whose (#449)
//
// Swift's observation tracking merges a nested scope's reads into the scope
// around it, and has no way to suspend that. A child host built inside its
// parent's scope therefore subscribed every ancestor to the child's reads:
// each change rebuilt the whole window, and cancelled the child's drags.
//
// So a host doesn't wrap its whole build in one scope. It opens a scope only
// around its own code: evaluating a body, a ForEach's content, a binding a
// modifier reads. Between those, with no scope open, it renders children in
// the usual order, and a child host's reads reach only the child host.

/// Which host the code running now reads for, and whether one of its scopes
/// is open. Render thread only.
struct GTKObservationScope {
    fileprivate static var current: (owner: GTKViewHost?, isOpen: Bool) = (nil, false)

    /// How many tracking scopes, of any host, are open on the stack now.
    /// A scope opened inside another (a child host in an app's own
    /// `GTKRenderable` container, which is tracked as a whole) must
    /// not read its build token: Swift would add that read to the scopes
    /// around it, and the child's next build, which changes the token,
    /// would rebuild every host around it.
    ///
    /// It must still be opened, though the scopes around it get its reads
    /// too: an open popover or cover is kept while its parent rebuilds, and
    /// the parent's new scope doesn't include its content's reads.
    fileprivate static var openScopes = 0

    #if DEBUG
    /// Scopes opened and not ended, for the tests: each is an observer on
    /// every property it read. Swift calls `onChange` once, as a scope ends.
    static var liveScopes: Int { liveLock.withLock { live } }
    private static let liveLock = NSLock()
    nonisolated(unsafe) private static var live = 0
    fileprivate static func countLive(_ change: Int) { liveLock.withLock { live += change } }
    #endif

    /// Run `work`, whose own reads are `owner`'s, starting with no scope
    /// open; with no owner, nobody's.
    static func with<T>(owner: GTKViewHost?, _ work: () -> T) -> T {
        let previous = current
        current = (owner, false)
        defer { current = previous }
        return work()
    }
}

#if canImport(Observation)
/// Ends observation scopes, which Swift only does when something they read
/// changes: each scope reads the token, and `endScopes` changes it. A scope
/// inside another one doesn't (`GTKObservationScope.openScopes`).
private final class GTKBuildToken: Observable, @unchecked Sendable {
    private let registrar = ObservationRegistrar()
    private let lock = NSLock()
    /// The thread in `endScopes`, whose `onChange` calls mean no change. A
    /// real change on another thread meanwhile still counts.
    private var endingThread: Thread?
    private var value: Int { 0 }

    var isEndingScopes: Bool {
        lock.lock()
        defer { lock.unlock() }
        return endingThread === Thread.current
    }

    func track() { registrar.access(self, keyPath: \.value) }

    func endScopes() {
        setEndingThread(Thread.current)
        registrar.withMutation(of: self, keyPath: \.value) {}
        setEndingThread(nil)
    }

    private func setEndingThread(_ thread: Thread?) {
        lock.lock()
        endingThread = thread
        lock.unlock()
    }
}
#endif

/// Run `work`, a piece of the current host's own code, with its @Observable
/// reads tracked: a change to one rebuilds that host. Anything rendered
/// inside is tracked with it, child hosts included, so render children
/// outside.
func gtkTrackOwnReads<T>(_ work: () -> T) -> T {
    guard let owner = GTKObservationScope.current.owner, !GTKObservationScope.current.isOpen else {
        return work()
    }
    GTKObservationScope.current.isOpen = true
    defer { GTKObservationScope.current.isOpen = false }
    return owner.withObservationRebuild(work)
}

/// A primitive that reads nothing @Observable while it renders or describes
/// itself, outside `gtkTrackOwnReads`: its child views render with no scope
/// open, so the child hosts among them keep their reads to themselves.
/// A leaf that only uses its stored values has it too, to save the scope.
///
/// A primitive without this is tracked as a whole. That's always safe, but
/// the parent then also rebuilds for the reads of child hosts inside it.
/// Before adding it, check `gtkCreateWidget` and `gtkDescribeNode`: wrap
/// every binding read and every call to a closure from the app.
protocol GTKRendersChildrenUntracked {}

/// GTK4-specific ViewHost that manages a stable GtkBox container.
/// On state change, rebuilds the body and swaps children.
/// Preserves focus and cursor position across rebuilds.
public class GTKViewHost: AnyViewHost, DependencyTrackingHost {
    /// With what the hosts inside this one read: a child may read an object
    /// that only this view observes.
    public var lastReadSet: Set<ObjectIdentifier>? {
        get { ownReadSet.map { own in hostsInside.reduce(into: own) { $0.formUnion($1.lastReadSet ?? []) } } }
        set { ownReadSet = newValue }
    }
    private var ownReadSet: Set<ObjectIdentifier>?
    public var lastInputSnapshot: [StorageSnapshot]?
    /// The hosts built in this one's scope: child views with state, lazy
    /// rows', a GeometryReader's content. Weak: their containers hold them.
    private var childHosts: [Weak] = []
    private struct Weak { weak var host: GTKViewHost? }
    private var hostsInside: [GTKViewHost] { childHosts.compactMap { $0.host }.filter(\.isAlive) }
    public let container: UnsafeMutablePointer<GtkWidget>
    let lifecycle: GTKLifecycle
    /// True when the lifecycle belongs to the parent host's pass, which
    /// then decides when its views disappear.
    private let lifecycleOwnedByParent: Bool
    let buildBody: () -> OpaquePointer
    /// Describes the body as a descriptor tree without creating widgets.
    var describeBody: (() -> GTK4DescriptorNode)? {
        get { describe.map { describe in { [lifecycle] in GTKDescribing.content(of: lifecycle, describe) } } }
        set { describe = newValue }
    }
    private var describe: (() -> GTK4DescriptorNode)?
    /// Retained descriptor state for narrow mutation path.
    var lastRetainedDescriptor: GTK4RetainedDescriptorNode?
    var retainedExecutor: GTK4RetainedExecutorNode?
    private let lock = NSLock()
    private var scheduled = false
    private var isContainerAlive = true
    private var suppressFocusRestoreOnce = false
    private var interactiveUpdateDepth = 0
    private var rebuildDeferredDuringInteraction = false
    private var pendingAnimation: Animation?
    /// True when the pending/next rebuild was requested by withObservationTracking's
    /// onChange callback. withObservationTracking is one-shot: once it fires, the
    /// observation is no longer registered, and the only way to re-subscribe is to
    /// run body through buildBodyWithTracking again. Therefore an observation-
    /// triggered rebuild must NOT be short-circuited by the Phase 7 inputsUnchanged
    /// optimization — that optimization only tracks @State / @Published generations
    /// and can't see @Observable mutations, so it would wrongly declare the inputs
    /// unchanged and leave observation permanently unsubscribed.
    private var observationDidFire = false
    /// The next rebuild must rebuild the body: no narrow update, no
    /// unchanged-inputs skip (#193).
    private var fullRebuildRequested = false
    /// See `contentReplaced(environment:)`.
    private var isContentReplaced = false
    /// True when this host's view owns `@State`-like storage.
    var holdsState = false
    var capturedEnvironment: EnvironmentValues

    /// Objects read by body via `@Environment(Type.self)` during the
    /// last successful render. Re-pushed into the environment before
    /// each rebuild so body's lookups find the same objects even when
    /// the originating `.environment(object)` modifier lives below
    /// this ViewHost in the render tree (and therefore isn't
    /// guaranteed to re-run the push before body's next read). Filled
    /// by `endEnvironmentReadTracking()` after each buildBody.
    private var capturedInjectedObjects: [ObjectIdentifier: AnyObject] = [:]

    /// True when `buildBody` tracks the body's own reads piece by piece
    /// (`gtkTrackOwnReads`), so child hosts build outside this host's
    /// scopes (#449). False for any other build closure, which is tracked
    /// as a whole, nested hosts included.
    var tracksOwnReads = false

    #if canImport(Observation)
    /// Read in every scope this host opens, unless it's inside another one.
    /// Changed by each new build, which ends the scopes of the build before
    /// it, and when the host goes.
    private let buildToken = GTKBuildToken()
    #endif
    /// Counts this host's builds. A scope the token doesn't end remembers
    /// the build that opened it, and is ignored after the next one began.
    /// Guarded by `lock`.
    private var buildGeneration = 0

    /// Install the captured ancestor environment plus every injected
    /// object body read during its last render. Called at each
    /// rebuild entry point instead of `setCurrentEnvironment(
    /// capturedEnvironment)` alone, so descendant `@Environment(
    /// Type.self)` lookups survive even when the pushing modifier
    /// lives inside a parent's body.
    private func installRebuildEnvironment() {
        var env = capturedEnvironment
        for (typeID, object) in capturedInjectedObjects {
            env.setObjectByID(typeID, object)
        }
        setCurrentEnvironment(env)
    }

    public convenience init(buildBody: @escaping () -> OpaquePointer) {
        self.init(buildBody: buildBody, lifecycle: nil)
    }

    /// `lifecycle` is the parent pass's lifecycle for this view, so it
    /// survives the parent rebuilding this host; nil for a host of its own.
    init(buildBody: @escaping () -> OpaquePointer, lifecycle: GTKLifecycle?) {
        self.lifecycle = lifecycle ?? GTKLifecycle()
        self.lifecycleOwnedByParent = lifecycle != nil
        self.buildBody = buildBody
        self.capturedEnvironment = getCurrentEnvironment()
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        self.container = box
        gtk_widget_set_hexpand(box, 0)
        gtk_widget_set_vexpand(box, 0)
        // Transparent so content backgrounds fill edge-to-edge
        applyCSSToWidget(box, properties: "background: transparent;")
        // A custom view's .layoutPriority and frame cap belong to the view
        // itself, so a stack reads them through its host (#142).
        gtkMarkLayoutTraitsPassthrough(box)

        // Attach self to the GTK widget for lifetime management.
        let retained = Unmanaged.passRetained(self).toOpaque()
        let gobject = UnsafeMutableRawPointer(box).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(
            gobject,
            "gtk-swift-view-host",
            retained,
            { userData in
                let hostRef = Unmanaged<GTKViewHost>.fromOpaque(userData!)
                hostRef.takeUnretainedValue().markContainerDestroyed()
                hostRef.release()
            }
        )
    }

    private func markContainerDestroyed() {
        // A parent's pass decides when a parent-owned lifecycle's views
        // disappear (usually: a rebuild recreates this host and reuses it).
        // A host of its own is gone for good. This runs while the container
        // is finalized, so the actions wait for the main loop.
        if !lifecycleOwnedByParent {
            lifecycle.deliver(lifecycle.teardown())
        }
        lock.lock()
        isContainerAlive = false
        scheduled = false
        lock.unlock()
        #if canImport(Observation)
        // Nothing will rebuild this host, so nothing else ends its scopes:
        // they'd stay on the model until what they read changes (#472).
        buildToken.endScopes()
        #endif
    }

    /// False once the host's container is destroyed.
    var isAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isContainerAlive
    }

    /// Schedule a rebuild that rebuilds the body even though no state it
    /// read changed: for state kept outside the body's inputs, such as the
    /// pages a NavigationStack remembers (#193).
    func scheduleFullRebuild() {
        lock.lock()
        fullRebuildRequested = true
        lock.unlock()
        scheduleRebuild()
    }

    /// What the body shows was replaced from outside (an open sheet's
    /// content, by its presenting view's rebuild): rebuild, though no state
    /// the body read changed. In place if that's enough.
    func contentReplaced(environment: EnvironmentValues) {
        capturedEnvironment = environment
        // The objects the last body read may have been replaced too; those
        // from outside the body are in `environment`.
        capturedInjectedObjects = [:]
        lock.lock()
        isContentReplaced = true
        lock.unlock()
        scheduleRebuild()
    }

    /// Rebuild the whole body at once: for a GeometryReader's new size.
    func rebuildNow() {
        lock.lock()
        fullRebuildRequested = true
        lock.unlock()
        rebuild()
    }

    /// Note that this host is built inside the one whose code runs now.
    func joinHostAround() { join(GTKViewHost.hostAround) }

    /// The host whose code runs now.
    static var hostAround: GTKViewHost? { GTKObservationScope.current.owner }

    func join(_ around: GTKViewHost?) {
        guard let around, around !== self else { return }
        around.childHosts.removeAll { $0.host?.isAlive != true || $0.host === self }
        around.childHosts.append(Weak(host: self))
    }

    /// Whether state this host's last pass read has changed since. State
    /// that no longer exists can't.
    private var ownReadsChanged: Bool {
        let reads = (lastInputSnapshot ?? []).filter { $0.storage != nil }
        return !reads.isEmpty && !inputsUnchanged(snapshot: reads)
    }

    /// Whether state read by the hosts inside this one has changed. One may
    /// read this view's @State through a @Binding, and only this host is
    /// told when that changes.
    private var readsInsideChanged: Bool {
        hostsInside.contains { $0.ownReadsChanged || $0.readsInsideChanged }
    }

    /// Update the hosts inside this one that read changed state, after an
    /// update in place. That goes by a description of a new copy of each
    /// child, which can't show what the child reads in its current state.
    private func updateHostsInside() {
        for host in hostsInside {
            if host.ownReadsChanged { host.scheduleRebuild() } else { host.updateHostsInside() }
        }
    }

    /// True between `scheduleRebuild()` and the rebuild running.
    var isRebuildScheduled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return scheduled
    }

    /// The hosts whose containers hold `widget`, innermost first.
    static func containingHosts(of widget: UnsafeMutablePointer<GtkWidget>) -> [GTKViewHost] {
        var hosts: [GTKViewHost] = []
        var current = gtk_widget_get_parent(widget)
        while let w = current {
            if let host = owner(ofContainer: w) { hosts.append(host) }
            current = gtk_widget_get_parent(w)
        }
        return hosts
    }

    public func scheduleRebuild() {
        lock.lock()
        let currentAnimation = getCurrentAnimation()
        defer { lock.unlock() }
        guard isContainerAlive else { return }
        // Scheduled even during an interaction (an IME composition, a drop
        // hover): `rebuild()` applies what it can in place and defers only
        // a full rebuild, as on Win32.
        if let currentAnimation {
            pendingAnimation = currentAnimation
        }
        guard !scheduled else { return }
        scheduled = true
        let retained = Unmanaged.passRetained(self)
        g_idle_add({ userData -> gboolean in
            let host = Unmanaged<GTKViewHost>.fromOpaque(userData!).takeRetainedValue()
            host.rebuild()
            return 0 // G_SOURCE_REMOVE
        }, retained.toOpaque())
    }

    public func beginInteractiveUpdate() {
        lock.lock()
        defer { lock.unlock() }
        guard isContainerAlive else { return }
        interactiveUpdateDepth += 1
    }

    public func endInteractiveUpdate() {
        lock.lock()
        guard interactiveUpdateDepth > 0 else {
            lock.unlock()
            return
        }
        interactiveUpdateDepth -= 1
        guard interactiveUpdateDepth == 0,
              rebuildDeferredDuringInteraction,
              isContainerAlive,
              !scheduled else {
            lock.unlock()
            return
        }
        rebuildDeferredDuringInteraction = false
        scheduled = true
        lock.unlock()

        let retained = Unmanaged.passRetained(self)
        g_idle_add({ userData -> gboolean in
            let host = Unmanaged<GTKViewHost>.fromOpaque(userData!).takeRetainedValue()
            host.rebuild()
            return 0
        }, retained.toOpaque())
    }

    public func suppressNextFocusRestore() {
        lock.lock()
        suppressFocusRestoreOnce = true
        lock.unlock()
    }

    /// Build the body as one pass (#173): views rendered in it register
    /// their lifecycle actions, which run from the main loop once the new
    /// widgets are in place. Every full build (initial render and rebuild)
    /// comes through here; the narrow update path doesn't, so it fires
    /// nothing.
    func buildBodyWithTracking() -> OpaquePointer {
        lifecycle.recorder.beginPass()
        let result = buildBodyObserved()
        lifecycle.deliver(lifecycle.commit(lifecycle.recorder.endPass()))
        return result
    }

    /// Build the body with observation tracking.  Any @Observable properties
    /// accessed during rendering are automatically tracked; when they change,
    /// scheduleRebuild() fires and the next rebuild re-registers tracking.
    private func buildBodyObserved() -> OpaquePointer {
        // Track `@Environment(Type.self)` reads so we can re-push the
        // same objects into env on rebuild even if the pushing
        // modifier lives below us in the render tree. Pairs with
        // `endEnvironmentReadTracking()` after body evaluates.
        beginEnvironmentReadTracking()

        lock.lock()
        buildGeneration += 1
        lock.unlock()
        #if canImport(Observation)
        // A change ends only the scopes that read it. End the others of the
        // last build too: they'd pile up on the model with every rebuild,
        // and rebuild this host for properties it no longer reads.
        buildToken.endScopes()
        #endif
        let result = tracksOwnReads
            ? GTKObservationScope.with(owner: self, buildBody)
            : GTKObservationScope.with(owner: self) { gtkTrackOwnReads(buildBody) }
        if let reads = endEnvironmentReadTracking() {
            capturedInjectedObjects = reads
        }
        return result
    }

    /// Render a child of this host's body that is realized after the body
    /// pass has finished: a row of a virtualized list, bound when it
    /// scrolls into view. Its reads would otherwise be tracked by no one,
    /// so a change to state that only the row reads (a selection the row
    /// highlights, say) would never rebuild the list. Credit them to this
    /// host, as if the row had been built during the body pass.
    ///
    /// Snapshots are only added to an existing non-empty snapshot: an
    /// empty one means "rebuild on every change", and adding entries to it
    /// would start skipping rebuilds that run today.
    func trackDeferredChildRender(_ render: () -> OpaquePointer) -> OpaquePointer {
        beginDependencyTracking()
        // `render` tracks the row's own reads itself (`gtkTrackOwnReads`);
        // a stateful view in the row has a host of its own.
        let result = GTKObservationScope.with(owner: self, render)
        if let tracking = endDependencyTracking() {
            ownReadSet?.formUnion(tracking.readSet)
            if let snapshot = lastInputSnapshot, !snapshot.isEmpty {
                lastInputSnapshot = snapshot + tracking.snapshots
            }
        }
        return result
    }

    // MARK: - Drags in flight

    /// Widgets whose drag gesture is between begin and end, by gesture state.
    /// Main thread only, like the rest of the rebuild path.
    private static var activeDrags: [ObjectIdentifier: UnsafeMutablePointer<GtkWidget>] = [:]
    /// Hosts updated by the narrow path during a drag; fully rebuilt after it.
    private static var hostsToReconcile: [ObjectIdentifier: GTKViewHost] = [:]

    static func beginDrag(_ id: ObjectIdentifier, widget: UnsafeMutablePointer<GtkWidget>) {
        activeDrags[id] = widget
    }

    /// Safe to call more than once for the same drag (end, cancel, teardown).
    /// A recorded host that still has a drag inside takes the narrow path
    /// again and is recorded again; every other one gets its full rebuild now.
    static func endDrag(_ id: ObjectIdentifier) {
        guard activeDrags.removeValue(forKey: id) != nil else { return }
        let hosts = hostsToReconcile
        hostsToReconcile = [:]
        for host in hosts.values {
            host.lock.lock()
            // Forces the full rebuild: an observation-triggered one is never
            // skipped as "inputs unchanged".
            host.observationDidFire = true
            host.lock.unlock()
            host.scheduleRebuild()
        }
    }

    private func hasDragInFlight() -> Bool {
        GTKViewHost.activeDrags.values.contains {
            $0 == container || gtk_widget_is_ancestor($0, container) != 0
        }
    }

    /// The host whose container is `widget`, if there is one.
    static func owner(ofContainer widget: UnsafeMutablePointer<GtkWidget>) -> GTKViewHost? {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        guard let raw = g_object_get_data(gobject, "gtk-swift-view-host") else { return nil }
        return Unmanaged<GTKViewHost>.fromOpaque(raw).takeUnretainedValue()
    }

    /// Run `work` with its @Observable reads tracked; a change to any of them
    /// schedules an observation-triggered rebuild of this host.
    fileprivate func withObservationRebuild<T>(_ work: () -> T) -> T {
        #if canImport(Observation)
        if #available(macOS 14.0, iOS 17.0, *) {
            let token = buildToken
            lock.lock()
            let generation = buildGeneration
            lock.unlock()
            #if DEBUG
            GTKObservationScope.countLive(1)
            #endif
            return withObservationTracking {
                if GTKObservationScope.openScopes == 0 { token.track() }
                GTKObservationScope.openScopes += 1
                defer { GTKObservationScope.openScopes -= 1 }
                return work()
            } onChange: { [weak self] in
                #if DEBUG
                GTKObservationScope.countLive(-1)
                #endif
                guard let self, !token.isEndingScopes else { return }
                self.lock.lock()
                guard generation == self.buildGeneration else {
                    self.lock.unlock()
                    return
                }
                self.observationDidFire = true
                self.lock.unlock()
                self.scheduleRebuild()
            }
        }
        #endif
        return work()
    }

    /// How many hosts are in `rebuild()`. Render thread only.
    static var fullRebuildDepth = 0

    /// How many times any host has replaced its widgets. Render thread only.
    private static var widgetRebuildCount = 0
    /// That count when `retainedExecutor`'s slots were last known current.
    private var slotsRebuildCount = 0

    func rebuild() {
        GTKViewHost.fullRebuildDepth += 1
        defer { GTKViewHost.fullRebuildDepth -= 1 }
        lock.lock()
        scheduled = false
        guard isContainerAlive else {
            lock.unlock()
            return
        }
        let shouldRestoreFocus = !suppressFocusRestoreOnce
        let animation = pendingAnimation
        pendingAnimation = nil
        suppressFocusRestoreOnce = false
        let fromObservation = observationDidFire
        observationDidFire = false
        let forceFull = fullRebuildRequested
        fullRebuildRequested = false
        let hasNewContent = isContentReplaced
        isContentReplaced = false
        lock.unlock()

        // --- Narrow mutation path: try text/color in-place update ---
        // An @Observable change normally skips it and takes the full rebuild:
        // the descriptor doesn't cover everything the render reads (a Button's
        // label, action closures), so an accepted narrow pass could leave the
        // widget stale and the one-shot observation without some dependencies.
        // The exception is a drag in flight inside this host: a full rebuild
        // would destroy the dragged widget and cancel the gesture. Then the
        // describe pass runs under observation tracking, and a full rebuild
        // when the drag ends picks up whatever the narrow passes missed.
        // A nested view that owns @State is described from a fresh copy, so
        // the pass applies only if it changes nothing inside one (#263): an
        // unrelated stateful sibling describes the same every time and
        // doesn't cancel the drag. A menu's items and actions, and a button's
        // label with a host of its own, can also wait for the drag to end
        // (`isEnoughOnlyDuringDrag`). These still take the full rebuild during
        // a drag, and cancel it:
        // - a change inside a view with its own @State (a value its parent
        //   passes in, a canvas there, which redraws on every pass), including
        //   the dragged control's own view when its parent re-describes it;
        // - anything the narrow path can't apply (a view appearing or going
        //   away, a leaf without a description such as a Toggle or TextField,
        //   a modifier other than text, color, padding or slider value).
        let duringDrag = fromObservation && hasDragInFlight()
        if !forceFull, !fromObservation || duringDrag,
           let describeBody = describeBody,
           let oldRetained = lastRetainedDescriptor,
           let retainedExecutor,
           let currentChild = gtk_widget_get_first_child(container) {

            let previousEnv = getCurrentEnvironment()
            installRebuildEnvironment()
            let described = duringDrag
                ? GTKObservationScope.with(owner: self) { gtkDescribeCapturingCanvasPayloads(describeBody) }
                : gtkDescribeCapturingCanvasPayloads(describeBody)
            setCurrentEnvironment(previousEnv)

            let newIdentified = gtkIdentifyDescriptorTree(described.descriptor)
            let canvasPayloads = gtkCanvasPayloadsByIdentity(
                descriptorRoot: newIdentified,
                payloads: described.canvasPayloads
            )
            let plan = gtkPlanDescriptorTree(old: oldRetained, new: newIdentified)
            // A child host that rebuilt since has replaced its widgets. Any
            // host counts: finding out whether it's a child costs as much.
            let oldExecutor = slotsRebuildCount == GTKViewHost.widgetRebuildCount
                ? retainedExecutor
                : gtkRefreshNativeSlots(
                    from: currentChild, descriptorRoot: newIdentified, executorRoot: retainedExecutor)

            if gtkCanApplyTextColorHostMutation(plan: plan, duringDrag: duringDrag),
               !duringDrag || gtkPlanLeavesStatefulViewsAlone(plan) {
                let action = gtkExecuteDescriptorPlan(
                    old: oldExecutor,
                    plan: plan,
                    canvasPayloadsByIdentity: canvasPayloads
                )

                // Verify all slots are still valid before mutating
                let allSlotsValid = gtkAllSlotsValid(action: action)
                if allSlotsValid {
                    let result = gtkApplyHookMutation(action: action)
                    if gtkHookMutationSucceeded(result) {
                        // Success — update retained state, skip full rebuild
                        lastRetainedDescriptor = gtkRetainDescriptorTree(newIdentified)
                        self.retainedExecutor = action.resultingNode
                        slotsRebuildCount = GTKViewHost.widgetRebuildCount
                        updateHostsInside()
                        if duringDrag {
                            GTKViewHost.hostsToReconcile[ObjectIdentifier(self)] = self
                        }
                        return
                    }
                }
            }
            // Fall through to full rebuild
        }

        // Phase 7: skip body evaluation if no storage was mutated since last render.
        // But NOT when withObservationTracking's onChange fired — that callback
        // only runs once, and re-subscribing requires running body through
        // buildBodyWithTracking again. inputsUnchanged only tracks @State /
        // @Published generations, so it can't detect @Observable mutations and
        // would wrongly report "unchanged" here, leaving observation dead.
        if !fromObservation, !forceFull, !hasNewContent,
           let snapshot = lastInputSnapshot,
           inputsUnchanged(snapshot: snapshot), !readsInsideChanged {
            return
        }

        // New content only: it can wait for a drag inside to end, which a
        // full rebuild would cancel.
        if hasNewContent, !fromObservation, !forceFull, hasDragInFlight() {
            GTKViewHost.hostsToReconcile[ObjectIdentifier(self)] = self
            return
        }

        // A full rebuild would destroy the widget being interacted with (a
        // text input composing, #249): defer it to the end of the
        // interaction, keeping what this one asked for, so the deferred
        // rebuild re-runs body under observation tracking and isn't skipped
        // as "inputs unchanged".
        lock.lock()
        if interactiveUpdateDepth > 0 {
            rebuildDeferredDuringInteraction = true
            if fromObservation { observationDidFire = true }
            if forceFull { fullRebuildRequested = true }
            if hasNewContent { isContentReplaced = true }
            if pendingAnimation == nil { pendingAnimation = animation }
            if !shouldRestoreFocus { suppressFocusRestoreOnce = true }
            lock.unlock()
            return
        }
        lock.unlock()

        g_object_ref(gpointer(container))
        defer { g_object_unref(gpointer(container)) }

        // Always save focus state before teardown — cursor/selection must
        // survive even when focus restore is suppressed (parity with Win32/Web).
        let focusInfo = saveFocusInfo(in: container)
        // A focused control that isn't a text input or scale (a button, which
        // GTK focuses on click or Tab, a toggle, a stepper's button):
        // restored after the rebuild by its key (#291), else a button by its
        // label, as on Win32 (#286).
        let controlFocus = focusInfo == nil ? saveControlFocus(in: container) : nil
        // The other text inputs' selections, restored by key (#291).
        let selections = saveTextSelections(in: container)
        // The focused input's PRIMARY selection, moved to a copy so removing
        // the input doesn't release it (#351).
        let primaryHandoff = handOffPrimarySelection(in: container)

        // Focus on a widget that isn't an input is cleared before teardown:
        // removing it would make GTK move focus to the window's first
        // focusable field, which @FocusState would report as that field
        // gaining focus ("Unfocus" ending focused) (#276). A focused button
        // gets focus back after the rebuild, if a button matches it.
        if focusInfo == nil, gtkWidgetContainsFocus(container), let root = gtk_widget_get_root(container) {
            gtk_root_set_focus(root, nil)
        }

        // Capture old animatable state before teardown
        var oldOpacity: Double? = nil
        var oldOffsetX: Double? = nil
        var oldOffsetY: Double? = nil
        var oldScaleX: Double? = nil
        var oldScaleY: Double? = nil
        var oldRotation: Double? = nil
        if animation != nil, let oldChild = gtk_widget_get_first_child(container) {
            oldOpacity = gtk_widget_get_opacity(oldChild)
            oldOffsetX = getWidgetDouble(oldChild, key: "gtk-swift-offset-x")
            oldOffsetY = getWidgetDouble(oldChild, key: "gtk-swift-offset-y")
            oldScaleX = getWidgetDouble(oldChild, key: "gtk-swift-scale-x")
            oldScaleY = getWidgetDouble(oldChild, key: "gtk-swift-scale-y")
            oldRotation = getWidgetDouble(oldChild, key: "gtk-swift-rotation")
        }

        GTKViewHost.widgetRebuildCount += 1

        // Remove old children. A focus loss sent while the focused widget is
        // removed waits until the new body is built (#276).
        gtkWithFocusLossesHeld {
            // A keyed input is found again by its key after the rebuild, or
            // stays unfocused when its view is gone (#291). Its focus is
            // cleared first, as a button's is above: removing the focused
            // widget would make GTK move focus to the window's first field.
            if focusInfo?.place != nil, gtkWidgetContainsFocus(container),
               let root = gtk_widget_get_root(container) {
                gtk_root_set_focus(root, nil)
            }
            while gtk_swift_is_widget(container) != 0, let child = gtk_widget_get_first_child(container) {
                gtk_box_remove(boxPointer(container), child)
            }
        }

        // Set up rebuild context
        let previousHost = GTKViewHost.getCurrentRebuilding()
        GTKViewHost.setCurrentRebuilding(self)

        // Restore environment for the rebuild pass
        let previousEnv = getCurrentEnvironment()
        installRebuildEnvironment()
        resetOnChangeTracking()
        // Note: clearViewIDRegistry() is NOT called here because the registry
        // is global. Clearing it during one host's rebuild would wipe IDs from
        // sibling hosts. Instead, registerViewID() overwrites stale entries
        // during rebuild, and the scrollTo liveness check handles any remaining
        // stale pointers.
        beginDependencyTracking()
        let widget = buildBodyWithTracking()
        if let tracking = endDependencyTracking() {
            lastReadSet = tracking.readSet
            lastInputSnapshot = tracking.snapshots
        }
        setCurrentEnvironment(previousEnv)

        GTKViewHost.setCurrentRebuilding(previousHost)

        let newChild = widgetFromOpaque(widget)
        let childHexpand = gtk_widget_get_hexpand(newChild) != 0
        let childVexpand = gtk_widget_get_vexpand(newChild) != 0
        gtk_widget_set_hexpand(container, childHexpand ? 1 : 0)
        gtk_widget_set_vexpand(container, childVexpand ? 1 : 0)
        if childHexpand {
            gtk_widget_set_halign(newChild, GTK_ALIGN_FILL)
        }
        if childVexpand {
            gtk_widget_set_valign(newChild, GTK_ALIGN_FILL)
        }
        gtk_box_append(boxPointer(container), newChild)

        // If this subtree contains a NavigationStack titlebar, refresh it on the window.
        // We intentionally do NOT clear (pass nil) when no titlebar is found, because
        // sibling ViewHosts (e.g. GestureDemo) would clear the NavigationStack's
        // header bar that lives in a different subtree.
        if let titlebar = findTitlebarInRebuiltTree(newChild) {
            gtk_swift_set_root_window_titlebar(newChild, titlebar)
        }

        // Animate the transition: set old values, add CSS transition, then
        // schedule idle callback to apply new values — triggers CSS transition.
        if let animation = animation {
            let newOpacity = gtk_widget_get_opacity(newChild)
            let newOffsetX = getWidgetDouble(newChild, key: "gtk-swift-offset-x") ?? 0
            let newOffsetY = getWidgetDouble(newChild, key: "gtk-swift-offset-y") ?? 0
            let newScaleX = getWidgetDouble(newChild, key: "gtk-swift-scale-x") ?? 1
            let newScaleY = getWidgetDouble(newChild, key: "gtk-swift-scale-y") ?? 1
            let newRotation = getWidgetDouble(newChild, key: "gtk-swift-rotation") ?? 0

            let opacityChanged = oldOpacity != nil && oldOpacity != newOpacity
            let transformChanged = (oldOffsetX != nil && (oldOffsetX != newOffsetX || oldOffsetY != newOffsetY))
                || (oldScaleX != nil && (oldScaleX != newScaleX || oldScaleY != newScaleY))
                || (oldRotation != nil && oldRotation != newRotation)

            if opacityChanged || transformChanged {
                let timing: String
                switch animation.curve {
                case .linear:    timing = "linear"
                case .easeIn:    timing = "ease-in"
                case .easeOut:   timing = "ease-out"
                case .easeInOut: timing = "ease-in-out"
                case .spring:    timing = "cubic-bezier(0.5, 1.8, 0.3, 0.8)"
                }
                let duration = String(format: "%.2f", animation.duration)
                applyCSSToWidget(newChild, properties: "transition: all \(duration)s \(timing);")

                // Set old values on the new widget
                if opacityChanged, let oldOp = oldOpacity {
                    gtk_widget_set_opacity(newChild, oldOp)
                }
                if transformChanged {
                    let ox = oldOffsetX ?? newOffsetX
                    let oy = oldOffsetY ?? newOffsetY
                    let sx = oldScaleX ?? newScaleX
                    let sy = oldScaleY ?? newScaleY
                    let r = oldRotation ?? newRotation
                    let oldTransform = buildTransformCSS(offsetX: ox, offsetY: oy, scaleX: sx, scaleY: sy, rotation: r)
                    if !oldTransform.isEmpty {
                        applyCSSToWidget(newChild, properties: oldTransform)
                    }
                }

                // On next frame, apply final values — CSS transition interpolates
                let ctx = AnimationTransitionContext(
                    widget: newChild,
                    targetOpacity: opacityChanged ? newOpacity : nil,
                    targetTransform: transformChanged
                        ? buildTransformCSS(offsetX: newOffsetX, offsetY: newOffsetY, scaleX: newScaleX, scaleY: newScaleY, rotation: newRotation)
                        : nil
                )
                let retained = Unmanaged.passRetained(ctx).toOpaque()
                g_idle_add({ userData -> gboolean in
                    let ctx = Unmanaged<AnimationTransitionContext>.fromOpaque(userData!).takeRetainedValue()
                    guard gtk_swift_is_widget(ctx.widget) != 0 else { return 0 }
                    if let opacity = ctx.targetOpacity {
                        gtk_widget_set_opacity(ctx.widget, opacity)
                    }
                    if let transform = ctx.targetTransform {
                        applyCSSToWidget(ctx.widget, properties: transform)
                    }
                    return 0 // G_SOURCE_REMOVE
                }, retained)
            }
        }

        // Restore focus/cursor to the matching input after rebuild.
        // When suppressed, skip grab_focus but still restore cursor/selection.
        // The focus losses held during teardown apply first: a restored
        // input's "enter" sets its @FocusState again, and one that is gone
        // stays cleared. Focus events here rebuild again only if they change
        // a value for good (#276).
        gtkSettlingFocus {
            gtkApplyHeldFocusLosses()
            restoreTextSelections(selections, in: newChild, except: focusInfo?.place)
            if let info = focusInfo {
                restoreFocusInfo(info, in: newChild, suppressFocus: !shouldRestoreFocus)
            } else if let control = controlFocus, shouldRestoreFocus {
                restoreControlFocus(control, in: newChild)
            }
        }
        if let primaryHandoff { finishPrimaryHandoff(primaryHandoff, in: container) }

        // Capture descriptor state for next rebuild's narrow mutation path
        if let describeBody = describeBody {
            let previousEnvForDesc = getCurrentEnvironment()
            installRebuildEnvironment()
            let described = gtkDescribeCapturingCanvasPayloads(describeBody)
            setCurrentEnvironment(previousEnvForDesc)

            let identified = gtkIdentifyDescriptorTree(described.descriptor)
            let canvasPayloads = gtkCanvasPayloadsByIdentity(
                descriptorRoot: identified,
                payloads: described.canvasPayloads
            )
            lastRetainedDescriptor = gtkRetainDescriptorTree(identified)
            var executor = gtkMakeExecutorTree(
                from: identified,
                canvasPayloadsByIdentity: canvasPayloads
            )
            executor = gtkCaptureSupportedNativeSlots(
                from: newChild,
                descriptorRoot: identified,
                executorRoot: executor
            )
            retainedExecutor = executor
            slotsRebuildCount = GTKViewHost.widgetRebuildCount
        }
    }

    // MARK: - Thread-local rebuild context

    static func getCurrentRebuilding() -> GTKViewHost? {
        guard let ptr = pthread_getspecific(rebuildingViewHostKey) else { return nil }
        return Unmanaged<GTKViewHost>.fromOpaque(ptr).takeUnretainedValue()
    }

    static func setCurrentRebuilding(_ host: GTKViewHost?) {
        if let host = host {
            let ptr = Unmanaged.passUnretained(host).toOpaque()
            pthread_setspecific(rebuildingViewHostKey, ptr)
        } else {
            pthread_setspecific(rebuildingViewHostKey, nil)
        }
    }
}

/// Recursively search a rebuilt subtree for a window titlebar attachment point.
private func findTitlebarInRebuiltTree(_ widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    if let data = g_object_get_data(gobject, "gtk-swift-window-titlebar") {
        return UnsafeMutableRawPointer(data).assumingMemoryBound(to: GtkWidget.self)
    }

    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    if typeName == "GtkStack" {
        let stackOp = OpaquePointer(widget)
        if let visibleChild = gtk_stack_get_visible_child(stackOp) {
            return findTitlebarInRebuiltTree(visibleChild)
        }
        return nil
    }

    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if let found = findTitlebarInRebuiltTree(c) {
            return found
        }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}

// MARK: - Animation transition context

/// Holds state for deferred animation on a rebuilt widget.
private class AnimationTransitionContext {
    let widget: UnsafeMutablePointer<GtkWidget>
    let targetOpacity: Double?
    let targetTransform: String?

    init(widget: UnsafeMutablePointer<GtkWidget>, targetOpacity: Double?, targetTransform: String?) {
        self.widget = widget
        self.targetOpacity = targetOpacity
        self.targetTransform = targetTransform
        g_object_ref(gpointer(widget))
    }

    deinit {
        g_object_unref(gpointer(widget))
    }
}

// MARK: - Focus preservation across rebuilds

/// Info about a focused editable widget, used to restore focus after rebuild.
private struct FocusInfo {
    /// DFS index of the focused input within the container tree: the
    /// fallback when it has no key, or its key is ambiguous.
    let editableIndex: Int
    /// The focused input's keyed control and its path in it (#291).
    var place: GTKInputPlace? = nil
    /// Cursor position within the editable text.
    let cursorPosition: Int
    /// Whether the focused widget was a GtkTextView (vs GtkEditable).
    let isTextView: Bool
    /// Whether the focused widget was a GtkScale/GtkRange (no cursor needed).
    let isScale: Bool
    /// Selection start offset (-1 if no selection).
    let selectionStart: Int
    /// Selection end offset (-1 if no selection).
    let selectionEnd: Int
}

/// Check if a widget is a focusable input (GtkEditable, GtkTextView, or GtkScale).
private func isFocusableInput(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    if gtk_swift_widget_is_editable(widget) != 0 { return true }
    if gtk_swift_widget_is_scale(widget) != 0 { return true }
    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    return typeName == "GtkTextView"
}

/// Check if a widget is a GtkScale/GtkRange.
private func isScale(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    return gtk_swift_widget_is_scale(widget) != 0
}

/// Check if a widget is a GtkTextView.
private func isTextView(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    return typeName == "GtkTextView"
}

/// Walk the widget subtree and find the focused editable, recording its DFS index and cursor.
private func saveFocusInfo(in container: UnsafeMutablePointer<GtkWidget>) -> FocusInfo? {
    var index = 0
    var focused: UnsafeMutablePointer<GtkWidget>?
    guard var info = findFocusedEditable(in: container, index: &index, focused: &focused) else { return nil }
    if let focused { info.place = gtkInputPlace(of: focused, in: container) }
    return info
}

private func findFocusedEditable(in widget: UnsafeMutablePointer<GtkWidget>, index: inout Int,
                                 focused: inout UnsafeMutablePointer<GtkWidget>?) -> FocusInfo? {
    guard gtk_swift_is_widget(widget) != 0 else { return nil }
    if gtk_widget_is_focus(widget) != 0 && isFocusableInput(widget) {
        focused = widget
        if isScale(widget) {
            // Scale/Range widgets need focus restored but have no cursor or selection.
            return FocusInfo(editableIndex: index, cursorPosition: 0, isTextView: false,
                             isScale: true, selectionStart: -1, selectionEnd: -1)
        } else {
            let text = textSelection(of: widget)
            return FocusInfo(editableIndex: index, cursorPosition: text.cursor, isTextView: text.isTextView,
                             isScale: false, selectionStart: text.start, selectionEnd: text.end)
        }
    }
    if isFocusableInput(widget) {
        index += 1
    }

    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if let info = findFocusedEditable(in: c, index: &index, focused: &focused) {
            return info
        }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}

/// A focused button, by its label and its position among the buttons with
/// that label (#286).
private struct ButtonFocus {
    let label: String
    let index: Int
}

/// A focused control other than a text input or scale: its keyed control
/// and path in it (#291), and, for a button, its label match (#286).
private struct ControlFocus {
    let place: GTKInputPlace?
    let button: ButtonFocus?
}

/// The focused control in `container`, if focus is on one (not an input).
private func saveControlFocus(in container: UnsafeMutablePointer<GtkWidget>) -> ControlFocus? {
    guard gtkWidgetContainsFocus(container), let root = gtk_widget_get_root(container),
          let focus = gtk_root_get_focus(root) else { return nil }
    let place = gtkInputPlace(of: focus, in: container)
    var button: ButtonFocus?
    if isButton(focus) {
        let label = buttonLabelText(focus)
        if let index = buttons(labelled: label, in: container).firstIndex(of: focus) {
            button = ButtonFocus(label: label, index: index)
        }
    }
    guard place != nil || button != nil else { return nil }
    return ControlFocus(place: place, button: button)
}

/// Focus the control in `widget` that matches `saved`: the one with its key
/// (#291); when its view is gone, none. Without a key, or with a key two
/// new controls share, a button by its label.
private func restoreControlFocus(_ saved: ControlFocus, in widget: UnsafeMutablePointer<GtkWidget>) {
    switch saved.place.map({ GTKKeyedWidgets(in: widget).lookUp($0) }) {
    case .found(let match)?:
        gtk_widget_grab_focus(match)
    case .gone?:
        return
    case .ambiguous?, nil:
        if let button = saved.button { restoreButtonFocus(button, in: widget) }
    }
}

/// Focus the button in `widget` that matches `saved`. With none (the button
/// is gone, or fewer share its label), focus stays cleared.
private func restoreButtonFocus(_ saved: ButtonFocus, in widget: UnsafeMutablePointer<GtkWidget>) {
    let labelled = buttons(labelled: saved.label, in: widget)
    guard saved.index < labelled.count else { return }
    gtk_widget_grab_focus(labelled[saved.index])
}

private func isButton(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    return g_type_check_instance_is_a(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self),
                                      gtk_button_get_type()) != 0
}

/// A button's label: the text of the labels in it, in order.
private func buttonLabelText(_ button: UnsafeMutablePointer<GtkWidget>) -> String {
    var texts: [String] = []
    func collect(_ widget: UnsafeMutablePointer<GtkWidget>) {
        if gtk_swift_is_label(widget) != 0, let text = gtk_label_get_text(OpaquePointer(widget)) {
            texts.append(String(cString: text))
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            collect(c)
            child = gtk_widget_get_next_sibling(c)
        }
    }
    collect(button)
    return texts.joined(separator: " ")
}

/// The buttons in `widget` whose label is `label`, in tree order.
private func buttons(labelled label: String, in widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
    var found: [UnsafeMutablePointer<GtkWidget>] = []
    func collect(_ widget: UnsafeMutablePointer<GtkWidget>) {
        guard gtk_swift_is_widget(widget) != 0 else { return }
        if isButton(widget), buttonLabelText(widget) == label {
            found.append(widget)
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            collect(c)
            child = gtk_widget_get_next_sibling(c)
        }
    }
    collect(widget)
    return found
}

/// Find the focused input again in the new subtree and grab focus + set
/// cursor/selection: the input of the same view, by its key (#291). When
/// its view is gone, nothing is focused, as in SwiftUI. An input without a
/// key, or a key two new inputs share, falls back to the nth input.
private func restoreFocusInfo(_ info: FocusInfo, in widget: UnsafeMutablePointer<GtkWidget>, suppressFocus: Bool = false) {
    var found: UnsafeMutablePointer<GtkWidget>?
    switch info.place.map({ GTKKeyedWidgets(in: widget).lookUp($0) }) {
    case .found(let match)?:
        var index = 0
        found = isFocusableInput(match) ? match : findNthEditable(in: match, targetIndex: 0, index: &index)
        guard found != nil else { return }
    case .gone?:
        // Its view is gone: nothing is focused (the focus was cleared
        // before teardown).
        return
    case .ambiguous?, nil:
        var index = 0
        found = findNthEditable(in: widget, targetIndex: info.editableIndex, index: &index)
    }
    if let target = found {
        // A composing input was kept across the rebuild (#249); moving its
        // cursor or focus could commit or cancel the composition.
        if gtkIsComposing(target) { return }
        if !suppressFocus {
            gtk_widget_grab_focus(target)
        }
        if info.isScale {
            // Scale only needs focus, no cursor or selection to restore.
            return
        }
        apply(TextSelection(isTextView: info.isTextView, cursor: info.cursorPosition,
                            start: info.selectionStart, end: info.selectionEnd), to: target)
    }
}

/// A text input's caret and selection (start and end -1 without one).
private struct TextSelection {
    let isTextView: Bool
    let cursor: Int
    let start: Int
    let end: Int
}

/// The caret and selection of `widget`, a GtkTextView or a GtkEditable.
private func textSelection(of widget: UnsafeMutablePointer<GtkWidget>) -> TextSelection {
    if isTextView(widget) {
        let tvPtr = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkTextView.self)
        let buffer = gtk_text_view_get_buffer(tvPtr)!
        var iter = GtkTextIter()
        gtk_text_buffer_get_iter_at_mark(buffer, &iter, gtk_text_buffer_get_insert(buffer))
        var selStart = GtkTextIter()
        var selEnd = GtkTextIter()
        let hasSel = gtk_text_buffer_get_selection_bounds(buffer, &selStart, &selEnd) != 0
        return TextSelection(isTextView: true, cursor: Int(gtk_text_iter_get_offset(&iter)),
                             start: hasSel ? Int(gtk_text_iter_get_offset(&selStart)) : -1,
                             end: hasSel ? Int(gtk_text_iter_get_offset(&selEnd)) : -1)
    }
    let editable = OpaquePointer(widget)
    var ss: gint = 0
    var se: gint = 0
    let hasSel = gtk_editable_get_selection_bounds(editable, &ss, &se) != 0
    return TextSelection(isTextView: false, cursor: Int(gtk_editable_get_position(editable)),
                         start: hasSel ? Int(ss) : -1, end: hasSel ? Int(se) : -1)
}

/// Put `selection` (or, without one, the caret) on `target`.
private func apply(_ selection: TextSelection, to target: UnsafeMutablePointer<GtkWidget>) {
    if selection.isTextView {
        guard isTextView(target) else { return }
        let tvPtr = UnsafeMutableRawPointer(target).assumingMemoryBound(to: GtkTextView.self)
        let buffer = gtk_text_view_get_buffer(tvPtr)!
        if selection.start >= 0 && selection.end >= 0 {
            var selStart = GtkTextIter()
            var selEnd = GtkTextIter()
            gtk_text_buffer_get_iter_at_offset(buffer, &selStart, gint(selection.start))
            gtk_text_buffer_get_iter_at_offset(buffer, &selEnd, gint(selection.end))
            gtk_text_buffer_select_range(buffer, &selStart, &selEnd)
        } else {
            var iter = GtkTextIter()
            gtk_text_buffer_get_iter_at_offset(buffer, &iter, gint(selection.cursor))
            gtk_text_buffer_place_cursor(buffer, &iter)
        }
    } else {
        guard gtk_swift_widget_is_editable(target) != 0 else { return }
        let editable = OpaquePointer(target)
        if selection.start >= 0 && selection.end >= 0 {
            // Also moves the cursor to the selection's end.
            gtk_editable_select_region(editable, gint(selection.start), gint(selection.end))
        } else {
            gtk_editable_set_position(editable, gint(selection.cursor))
        }
    }
}

/// The text inputs' selections, each by its keyed control (#291). Only
/// keyed inputs: before #291 no other input's selection was restored.
private func saveTextSelections(in container: UnsafeMutablePointer<GtkWidget>) -> [(GTKInputPlace, TextSelection)] {
    var saved: [(GTKInputPlace, TextSelection)] = []
    func collect(_ widget: UnsafeMutablePointer<GtkWidget>) {
        guard gtk_swift_is_widget(widget) != 0 else { return }
        if isFocusableInput(widget), !isScale(widget) {
            // An entry's text widget is its delegate: the entry stands for it.
            if let place = gtkInputPlace(of: widget, in: container) {
                saved.append((place, textSelection(of: widget)))
            }
            return
        }
        var child = gtk_widget_get_first_child(widget)
        while let c = child {
            collect(c)
            child = gtk_widget_get_next_sibling(c)
        }
    }
    collect(container)
    return saved
}

/// Put each saved selection back on the input of the same view, except the
/// focused one's (restored with the focus). An input that's gone, or whose
/// key two new inputs share, is skipped; so is one composing (#249).
private func restoreTextSelections(_ saved: [(GTKInputPlace, TextSelection)],
                                   in widget: UnsafeMutablePointer<GtkWidget>,
                                   except focused: GTKInputPlace?) {
    guard !saved.isEmpty else { return }
    let keyed = GTKKeyedWidgets(in: widget)
    for (place, selection) in saved {
        if let focused, focused.key.matches(place.key) { continue }
        guard case .found(let match) = keyed.lookUp(place) else { continue }
        var index = 0
        guard let target = isFocusableInput(match) ? match
                : findNthEditable(in: match, targetIndex: 0, index: &index),
              !gtkIsComposing(target) else { continue }
        apply(selection, to: target)
    }
}

/// PRIMARY handed from the focused input to a copy of its selected text,
/// for the length of a rebuild (#351).
private struct PrimaryHandoff {
    let clipboard: OpaquePointer
    let copy: UnsafeMutablePointer<GdkContentProvider>
    let text: String
}

/// #351: a focused text input with a selection owns PRIMARY. Removing it
/// releases PRIMARY (`XSetSelectionOwner(None)` on X11), and the restored
/// input claims it again a moment later. When both land in the same server
/// millisecond, GDK takes the release's late event for another client's
/// claim and detaches the restored input's content, and GtkText collapses
/// the restored selection to its start. Handing PRIMARY to a copy of the
/// text first is a claim by this app, which raises no such event, and the
/// removed input no longer owns PRIMARY, so it releases nothing.
private func handOffPrimarySelection(in container: UnsafeMutablePointer<GtkWidget>) -> PrimaryHandoff? {
    guard let focus = focusedWidget(in: container),
          // A composing input is kept across the rebuild (#249).
          !gtkIsComposing(focus),
          let selected = selectedText(of: focus),
          let clipboard = gtk_widget_get_primary_clipboard(focus),
          gdk_clipboard_is_local(clipboard) != 0,
          let content = gdk_clipboard_get_content(clipboard),
          // PRIMARY holds this input's selection, not another window's.
          primaryContent(content, isSelectionOf: focus, selected) else { return nil }
    gdk_clipboard_set_text(clipboard, selected)
    guard let copy = gdk_clipboard_get_content(clipboard) else { return nil }
    g_object_ref(gpointer(copy))
    return PrimaryHandoff(clipboard: clipboard, copy: copy, text: selected)
}

/// After the restore: the restored input, with the same selection, claims
/// PRIMARY itself when its window is active, and the copy stands for it
/// until then. Otherwise PRIMARY is released, as removing the input would
/// have.
private func finishPrimaryHandoff(_ handoff: PrimaryHandoff, in container: UnsafeMutablePointer<GtkWidget>) {
    defer { g_object_unref(gpointer(handoff.copy)) }
    guard gdk_clipboard_get_content(handoff.clipboard) == handoff.copy else { return }
    if let focus = focusedWidget(in: container), selectedText(of: focus) == handoff.text { return }
    gdk_clipboard_set_content(handoff.clipboard, nil)
}

/// The window's focus widget, when it's inside `container`.
private func focusedWidget(in container: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
    guard let root = gtk_widget_get_root(container),
          let focus = gtk_root_get_focus(root),
          gtk_widget_is_ancestor(focus, container) != 0 else { return nil }
    return focus
}

/// The text selected in `widget`, a GtkTextView or a GtkEditable; nil
/// without a selection.
private func selectedText(of widget: UnsafeMutablePointer<GtkWidget>) -> String? {
    if isTextView(widget) {
        let textView = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkTextView.self)
        let buffer = gtk_text_view_get_buffer(textView)!
        var start = GtkTextIter(), end = GtkTextIter()
        guard gtk_text_buffer_get_selection_bounds(buffer, &start, &end) != 0,
              let chars = gtk_text_buffer_get_text(buffer, &start, &end, 0) else { return nil }
        defer { g_free(chars) }
        return String(cString: chars)
    }
    guard gtk_swift_widget_is_editable(widget) != 0 else { return nil }
    let editable = OpaquePointer(widget)
    var start: gint = 0, end: gint = 0
    guard gtk_editable_get_selection_bounds(editable, &start, &end) != 0,
          let chars = gtk_editable_get_chars(editable, start, end) else { return nil }
    defer { g_free(chars) }
    return String(cString: chars)
}

/// Whether PRIMARY's `content` is the selection of `widget`, whose selected
/// text is `selected`. A GtkText's content offers that text. A text view's
/// buffer offers only the buffer itself (it's serialized to text on
/// request), so it's compared with the view's buffer.
private func primaryContent(_ content: UnsafeMutablePointer<GdkContentProvider>,
                            isSelectionOf widget: UnsafeMutablePointer<GtkWidget>,
                            _ selected: String) -> Bool {
    guard isTextView(widget) else { return stringValue(of: content) == selected }
    let textView = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkTextView.self)
    var value = GValue()
    g_value_init(&value, gtk_text_buffer_get_type())
    defer { g_value_unset(&value) }
    guard gdk_content_provider_get_value(content, &value, nil) != 0,
          let buffer = g_value_get_object(&value) else { return false }
    return UnsafeMutableRawPointer(buffer) == UnsafeMutableRawPointer(gtk_text_view_get_buffer(textView))
}

/// The text a content provider offers, or nil.
private func stringValue(of provider: UnsafeMutablePointer<GdkContentProvider>) -> String? {
    var value = GValue()
    g_value_init(&value, g_type_from_name("gchararray"))
    defer { g_value_unset(&value) }
    guard gdk_content_provider_get_value(provider, &value, nil) != 0,
          let chars = g_value_get_string(&value) else { return nil }
    return String(cString: chars)
}

private func findNthEditable(in widget: UnsafeMutablePointer<GtkWidget>, targetIndex: Int, index: inout Int) -> UnsafeMutablePointer<GtkWidget>? {
    guard gtk_swift_is_widget(widget) != 0 else { return nil }
    if isFocusableInput(widget) {
        if index == targetIndex {
            return widget
        }
        index += 1
    }

    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if let found = findNthEditable(in: c, targetIndex: targetIndex, index: &index) {
            return found
        }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}
