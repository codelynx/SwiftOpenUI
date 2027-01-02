import CGTK
import CGTKBridge
import Foundation
import SwiftOpenUI

// Drags (`.gesture(DragGesture(...))` and `.onDrag`), with SwiftUI's rules
// as measured (docs/proposals/canvas-gradients-drag-gesture.md).
//
// A drag belongs to its place in the view tree, not to one widget: a full
// rebuild destroys the dragged widget, and its GtkGesture with it, while the
// drag goes on. So the gesture only begins the press, and claims it when a
// drag takes it, which is how the buttons and taps around lose their click.
// The moves and the release come from a controller on the window, which a
// rebuild keeps, and the view rendered again at the same place gives the
// press its newest handlers.

// What a press becomes is the core's `DragPress`, with points in the
// window's coordinates (or, without a window, in the pressed widget's).

/// An affine transform between two widgets' coordinates.
struct GTKDragTransform {
    var origin = (x: 0.0, y: 0.0)
    var xAxis = (x: 1.0, y: 0.0)
    var yAxis = (x: 0.0, y: 1.0)

    init() {}

    /// From `widget`'s to `target`'s; nil if they aren't in one window.
    init?(from widget: UnsafeMutablePointer<GtkWidget>, to target: UnsafeMutablePointer<GtkWidget>) {
        func map(_ x: Float, _ y: Float) -> (x: Double, y: Double)? {
            var point = graphene_point_t(x: x, y: y), result = graphene_point_t()
            guard gtk_widget_compute_point(widget, target, &point, &result) != 0 else { return nil }
            return (Double(result.x), Double(result.y))
        }
        // Far apart: graphene counts in single precision.
        guard let o = map(0, 0), let x = map(1024, 0), let y = map(0, 1024) else { return nil }
        origin = o
        xAxis = ((x.x - o.x) / 1024, (x.y - o.y) / 1024)
        yAxis = ((y.x - o.x) / 1024, (y.y - o.y) / 1024)
    }

    /// `handlers` of the target, for values in the widget's coordinates.
    func apply(_ handlers: DragHandlers) -> DragHandlers {
        func convert(_ action: @escaping (DragGestureValue) -> Void) -> (DragGestureValue) -> Void {
            { value in
                let from = apply(value.startLocation), to = apply(value.location)
                action(DragGestureValue(startLocation: from, location: to,
                                        translation: (width: to.x - from.x, height: to.y - from.y)))
            }
        }
        return DragHandlers(onChanged: handlers.onChanged.map(convert), onEnded: handlers.onEnded.map(convert))
    }

    func apply(_ p: (x: Double, y: Double)) -> (x: Double, y: Double) {
        (origin.x + p.x * xAxis.x + p.y * yAxis.x, origin.y + p.x * xAxis.y + p.y * yAxis.y)
    }
}

// MARK: - Drag views

/// A `DragGestureView` rendered on a widget.
final class GTKDragRegistration {
    let minimumDistance: Double
    /// Bound to the environment it was rendered in.
    private(set) var handlers: DragHandlers
    /// The lifecycle keeps its drags (`renderedDrags`), so not the reverse.
    private weak var lifecycle: GTKLifecycle?
    private let identity: ViewIdentity?
    var place: DragPlace? {
        guard let lifecycle, let identity else { return nil }
        return DragPlace(lifecycle: lifecycle, identity: identity)
    }
    /// When it was rendered, to tell a tap gesture inside it (rendered
    /// before) from one around it.
    let sequence = gtkNextGestureSequence()
    fileprivate(set) weak var target: GTKDragTarget?
    private let environment = getCurrentEnvironment()

    init(minimumDistance: Double, handlers: DragHandlers, lifecycle: GTKLifecycle? = nil,
         identity: ViewIdentity? = nil) {
        self.minimumDistance = minimumDistance
        self.handlers = DragHandlers()
        self.lifecycle = lifecycle
        self.identity = identity
        bind(handlers)
    }

    /// The view was updated in place.
    func update(_ handlers: DragHandlers) {
        bind(handlers)
        GTKDragEvents.rendered(self)
    }

    private func bind(_ new: DragHandlers) {
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(environment)
        defer { setCurrentEnvironment(previous) }
        handlers = DragHandlers(onChanged: new.onChanged.map { bindActionToCurrentEnvironment($0) },
                                onEnded: new.onEnded.map { bindActionToCurrentEnvironment($0) })
    }
}

/// The drags on one widget and the gesture that begins them. A view and the
/// drags around it may share a widget.
final class GTKDragTarget {
    fileprivate let gesture: OpaquePointer
    fileprivate let widget: UnsafeMutablePointer<GtkWidget>
    /// The innermost first.
    private(set) var registrations: [GTKDragRegistration] = []
    /// Its press without a window.
    fileprivate var alone: DragPress?

    /// Of the gesture, and of its widget.
    private static let key = "gtk-swift-drag-state"

    private init(gesture: OpaquePointer, widget: UnsafeMutablePointer<GtkWidget>) {
        self.gesture = gesture
        self.widget = widget
    }

    static func on(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKDragTarget? { of(gpointer(widget)) }

    private static func of(_ object: gpointer) -> GTKDragTarget? {
        g_object_get_data(object.assumingMemoryBound(to: GObject.self), key)
            .map { Unmanaged<GTKDragTarget>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Put `registration` on `widget`, around those already there.
    static func add(_ registration: GTKDragRegistration, to widget: UnsafeMutablePointer<GtkWidget>) {
        let target = on(widget) ?? make(for: widget)
        registration.target = target
        target.registrations.append(registration)
        GTKDragEvents.rendered(registration)
    }

    private static func make(for widget: UnsafeMutablePointer<GtkWidget>) -> GTKDragTarget {
        let gesture = gtk_gesture_drag_new()!
        let target = GTKDragTarget(gesture: gesture, widget: widget)
        g_object_set_data_full(gpointer(gesture).assumingMemoryBound(to: GObject.self), key,
                               Unmanaged.passRetained(target).toOpaque()) { raw in
            GTKDragEvents.gone(Unmanaged<GTKDragTarget>.fromOpaque(raw!).takeRetainedValue())
        }
        // The gesture goes with the widget, and the target with it.
        g_object_set_data(gpointer(widget).assumingMemoryBound(to: GObject.self), key,
                          Unmanaged.passUnretained(target).toOpaque())

        typealias Sequence = @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void
        let begin: Sequence = { gesture, sequence, _ in
            if let target = GTKDragTarget.of(gesture!) { GTKDragEvents.begin(target, sequence) }
        }
        let cancel: Sequence = { gesture, _, _ in
            if let target = GTKDragTarget.of(gesture!) { GTKDragEvents.canceled(target) }
        }
        typealias Offset = @convention(c) (gpointer?, Double, Double, gpointer?) -> Void
        let dragBegin: Offset = { gesture, x, y, _ in
            if let target = GTKDragTarget.of(gesture!) { GTKDragEvents.beginAlone(target, at: (x, y)) }
        }
        let dragUpdate: Offset = { gesture, x, y, _ in
            if let target = GTKDragTarget.of(gesture!) { GTKDragEvents.moveAlone(target, by: (x, y)) }
        }
        let dragEnd: Offset = { gesture, x, y, _ in
            if let target = GTKDragTarget.of(gesture!) { GTKDragEvents.releaseAlone(target, by: (x, y)) }
        }
        for (signal, handler) in [("begin", begin), ("cancel", cancel), ("end", cancel)] {
            g_signal_connect_data(gpointer(gesture), signal, unsafeBitCast(handler, to: GCallback.self),
                                  nil, nil, GConnectFlags(rawValue: 0))
        }
        for (signal, handler) in [("drag-begin", dragBegin), ("drag-update", dragUpdate), ("drag-end", dragEnd)] {
            g_signal_connect_data(gpointer(gesture), signal, unsafeBitCast(handler, to: GCallback.self),
                                  nil, nil, GConnectFlags(rawValue: 0))
        }
        gtk_swift_add_gesture(widget, gesture)
        return target
    }

    /// Whether the gesture follows events of a window.
    fileprivate var hasEvent: Bool {
        gtk_gesture_get_last_event(gesture, gtk_gesture_get_last_updated_sequence(gesture)) != nil
    }

    /// Take the press from everything else: the buttons and taps around and
    /// inside don't get its click.
    fileprivate func claim() { gtk_gesture_set_state(gesture, GTK_EVENT_SEQUENCE_CLAIMED) }
}

extension DragGestureView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    private var handlers: DragHandlers { DragHandlers(onChanged: onChanged, onEnded: onEnded) }

    /// One step down the path: a drag right inside, as in
    /// `AnyView(x.gesture(a)).gesture(b)`, is another place than this one.
    private func atContentPath<R>(_ body: () -> R) -> R { withViewPathComponent(.child(0), body) }

    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Transparent wrapper: describe content so Canvas (and other
        // describable children) participate in the narrow mutation path.
        // The new handlers go to the rendered view if that path is taken.
        let childDescriptor = atContentPath { gtkDescribeView(content) }
        GTKDescribedDrags.note(ViewIdentity(path: currentViewPath, type: Self.self), handlers)
        return GTK4DescriptorNode(
            kind: .composite,
            typeName: "DragGestureView",
            children: [childDescriptor]
        )
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = gtkGestureTarget(atContentPath { gtkRenderView(content) })
        let lifecycle = gtkCurrentPassLifecycle()
        let identity = ViewIdentity(path: currentViewPath, type: Self.self)
        let registration = GTKDragRegistration(minimumDistance: minimumDistance, handlers: handlers,
                                               lifecycle: lifecycle, identity: identity)
        // Also a disabled one, which the in-place update finds then.
        lifecycle?.renderedDrags.append((identity, registration))
        guard getCurrentEnvironment().isEnabled else { return opaqueFromWidget(widget) }  // see TapGestureView
        GTKDragTarget.add(registration, to: widget)
        return opaqueFromWidget(widget)
    }
}

/// The drags met while a host's content is described, with their new
/// handlers, for an update in place.
struct GTKDescribedDrags {
    private var drags: [(ViewIdentity, DragHandlers)] = []
    private static var current: GTKDescribedDrags?

    static func capture<T>(_ describe: () -> T) -> (T, GTKDescribedDrags) {
        let previous = current
        current = GTKDescribedDrags()
        defer { current = previous }
        let result = describe()
        return (result, current!)
    }

    /// A view with a host of its own is described from a copy: its drags
    /// are its own host's.
    fileprivate static func note(_ identity: ViewIdentity, _ handlers: DragHandlers) {
        if !GTKDescribing.isInsideOtherHost { current?.drags.append((identity, handlers)) }
    }

    /// The rendered drags that take them; nil if that isn't clear for one.
    func matched(in lifecycle: GTKLifecycle) -> [(GTKDragRegistration, DragHandlers)]? {
        var result: [(GTKDragRegistration, DragHandlers)] = []
        for (identity, handlers) in drags {
            let rendered = lifecycle.renderedDrags.filter { $0.identity == identity }
            guard rendered.count == 1 else { return nil }
            result.append((rendered[0].registration, handlers))
        }
        return result
    }
}

// MARK: - Events

/// The press in progress and the events that make it.
enum GTKDragEvents {
    private struct Current {
        let press: DragPress
        /// For each view pressed, from the press's points to its own, as the
        /// press began.
        var toViews: [(place: DragPlace?, transform: GTKDragTransform)] = []
        /// The window (or popover) whose controller follows it.
        let window: UnsafeMutablePointer<GtkWidget>
        /// The touch; nil for the mouse.
        let sequence: OpaquePointer?
        /// The press event, retained: each view it reaches adds its drags.
        let event: OpaquePointer?
        /// A button or tap under the pointer may get this press as its click.
        var mayBeClick = false
    }
    private static var current: Current?

    /// Whether a drag took the last press: then it's no click for the taps,
    /// also if a rebuild replaced the gesture that would have claimed it.
    private(set) static var tookPress = false

    /// The press in progress.
    static var press: DragPress? { current?.press }

    /// A press reached `target`, from the inside out.
    fileprivate static func begin(_ target: GTKDragTarget, _ sequence: OpaquePointer?) {
        guard let event = gtk_gesture_get_last_event(target.gesture, sequence),
              let window = gtk_widget_get_native(target.widget).map({
                  UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWidget.self)
              }) else { return beginAlone(target) }
        if current?.event != event {
            // A second pointer doesn't end a drag, unless its window lost the
            // first one, as to a modal window.
            if let current, current.sequence != sequence, isActive(current.window) { return }
            start(at: point(of: event, in: window), in: window, sequence: sequence, event: event)
        }
        reach(target)
    }

    /// Begin a press at `point` of `window`.
    static func start(at point: DragPress.Point, in window: UnsafeMutablePointer<GtkWidget>,
                      sequence: OpaquePointer? = nil, event: OpaquePointer? = nil) {
        end()
        tookPress = false
        follow(window)
        if let event { gdk_event_ref(event) }
        current = Current(press: DragPress(start: point), window: window, sequence: sequence, event: event)
    }

    /// The press begun in a window reached `target`: add its drags.
    static func reach(_ target: GTKDragTarget) {
        guard let press = current?.press, press.active == nil,
              let window = current?.window,
              let toView = GTKDragTransform(from: window, to: target.widget),
              let inside = clicksInside(target, at: press.start, in: window) else { return }
        for (registration, hasClickInside) in zip(target.registrations, inside) {
            current?.toViews.append((registration.place, toView))
            press.add(drag(registration, hasClickInside: hasClickInside, toView: toView))
        }
        guard current?.press === press else { return }
        current?.mayBeClick = hasClick(at: press.start, in: window)
        track()
        // Nothing inside takes the click: the press is the drags' from here.
        if press.active != nil { take(press) }
    }

    private static func drag(_ registration: GTKDragRegistration, hasClickInside: Bool,
                             toView: GTKDragTransform) -> DragPress.Drag {
        .init(minimumDistance: registration.minimumDistance, hasClickInside: hasClickInside, origin: (0, 0),
              place: registration.place, handlers: toView.apply(registration.handlers), view: registration)
    }

    /// The newest render of a drag.
    private static func target(of drag: DragPress.Drag?) -> GTKDragTarget? {
        (drag?.view as? GTKDragRegistration)?.target
    }

    /// Whether something between the pointer and each of `target`'s drags
    /// takes a click; nil if it takes the whole press.
    private static func clicksInside(_ target: GTKDragTarget, at point: DragPress.Point,
                                     in window: UnsafeMutablePointer<GtkWidget>) -> [Bool]? {
        var node = gtk_widget_pick(window, point.x, point.y, GTK_PICK_DEFAULT)
        var clickInside = false
        while let widget = node {
            switch gtkInnerControl(widget) {
            case .press: return nil
            case .click: clickInside = true
            case nil: break
            }
            let tap = gtkClickGestureSequence(of: widget)
            if widget == target.widget {
                // A tap rendered before a drag is inside it.
                return target.registrations.map { drag in clickInside || (tap.map { $0 < drag.sequence } ?? false) }
            }
            if tap != nil { clickInside = true }
            node = gtk_widget_get_parent(widget)
        }
        return target.registrations.map { _ in clickInside }
    }

    private static func hasClick(at point: DragPress.Point, in window: UnsafeMutablePointer<GtkWidget>) -> Bool {
        var node = gtk_widget_pick(window, point.x, point.y, GTK_PICK_DEFAULT)
        while let widget = node {
            if gtkInnerControl(widget) == .click || gtkClickGestureSequence(of: widget) != nil { return true }
            node = gtk_widget_get_parent(widget)
        }
        return false
    }

    /// Whether a full rebuild of `container`'s content would lose a click: the
    /// press in it isn't a drag yet, and a button or tap waits for its release.
    static func holdsRebuild(of container: UnsafeMutablePointer<GtkWidget>) -> Bool {
        guard let current, current.mayBeClick, current.press.active == nil,
              let pressed = gtk_widget_pick(current.window, current.press.start.x, current.press.start.y, GTK_PICK_DEFAULT)
        else { return false }
        return pressed == container || gtk_widget_is_ancestor(pressed, container) != 0
    }

    private static func isActive(_ window: UnsafeMutablePointer<GtkWidget>) -> Bool {
        guard let root = gtk_widget_get_root(window) else { return false }
        return gtk_window_is_active(windowPointer(UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self))) != 0
    }

    /// The drag at a place was rendered anew.
    fileprivate static func rendered(_ registration: GTKDragRegistration) {
        guard let place = registration.place else { return }
        registration.target?.alone?.update(place, with: registration.handlers, view: registration)
        guard let current, let toView = current.toViews.first(where: { $0.place == place })?.transform else { return }
        current.press.update(place, with: toView.apply(registration.handlers), view: registration)
        track()
    }

    /// The widget of `target` is gone.
    fileprivate static func gone(_ target: GTKDragTarget) {
        endAlone(target)
        if current != nil { GTKViewHost.dragWidgetGone(target.widget) }
    }

    /// Tell the hosts which widget is dragged.
    private static func track() {
        guard let current,
              let target = target(of: current.press.active ?? current.press.drags.first) else { return }
        GTKViewHost.beginDrag(ObjectIdentifier(current.press), widget: target.widget,
                              outlivesWidget: true)
    }

    private static func take(_ press: DragPress) {
        tookPress = true
        target(of: press.active)?.claim()
        // Rebuilds held for the press (a click that moved focus) run now.
        gtkPointerReleased()
    }

    /// A button, text field or scroll view took the press, or the gesture's
    /// widget went.
    fileprivate static func canceled(_ target: GTKDragTarget) {
        endAlone(target)
        guard let current else { return }
        // A rebuild cancels the gestures of the widgets it replaces; the drag
        // goes on.
        guard GTKViewHost.fullRebuildDepth == 0, gtk_widget_get_mapped(target.widget) != 0,
              self.target(of: current.press.active ?? current.press.drags.first) === target else { return }
        end()
    }

    static func move(to point: DragPress.Point) {
        guard let press else { return }
        let wasActive = press.active != nil
        press.move(to: point)
        guard !wasActive, press.active != nil, self.press === press else { return }
        // It may have begun on a button: that gets no click.
        take(press)
        track()
    }

    /// Returns whether a drag took the press; if not, it was a click.
    @discardableResult
    static func release(at point: DragPress.Point) -> Bool {
        guard let press else { return false }
        clear()
        let isDrag = press.release(at: point)
        if isDrag {
            tookPress = true
            target(of: press.active ?? press.drags.first)?.claim()
        }
        GTKViewHost.endDrag(ObjectIdentifier(press))
        gtkRunHeldRebuilds()
        return isDrag
    }

    /// End the press, calling nothing.
    static func end() {
        guard let press else { return }
        clear()
        GTKViewHost.endDrag(ObjectIdentifier(press))
        gtkRunHeldRebuilds()
    }

    private static func clear() {
        if let event = current?.event { gdk_event_unref(event) }
        current = nil
    }

    // MARK: The window's events

    private static let windowKey = "gtk-swift-drag-events"

    /// Have the events of `window` move and end presses. The controller
    /// stays: it does nothing without a press.
    private static func follow(_ window: UnsafeMutablePointer<GtkWidget>) {
        let object = gpointer(window).assumingMemoryBound(to: GObject.self)
        guard g_object_get_data(object, windowKey) == nil else { return }
        g_object_set_data_full(object, windowKey, gpointer(window)) { window in
            if GTKDragEvents.current?.window == window?.assumingMemoryBound(to: GtkWidget.self) { GTKDragEvents.end() }
        }
        let controller = gtk_event_controller_legacy_new()!
        // Before a control inside sees them.
        gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE)
        let handler: @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> gboolean = { controller, event, _ in
            if let event, let window = gtk_event_controller_get_widget(OpaquePointer(controller!)) {
                GTKDragEvents.handle(event, in: window)
            }
            return 0 // let the event through
        }
        g_signal_connect_data(gpointer(controller), "event", unsafeBitCast(handler, to: GCallback.self),
                              nil, nil, GConnectFlags(rawValue: 0))
        gtk_widget_add_controller(window, controller)
    }

    private static func handle(_ event: OpaquePointer, in window: UnsafeMutablePointer<GtkWidget>) {
        guard let current, current.window == window else { return }
        let sequence = gdk_event_get_event_sequence(event)
        switch gdk_event_get_event_type(event) {
        case GDK_MOTION_NOTIFY:
            guard current.sequence == nil else { return }
            // The release got lost, for example to another window.
            guard gdk_event_get_modifier_state(event).rawValue & GDK_BUTTON1_MASK.rawValue != 0 else { return end() }
            move(to: point(of: event, in: window))
        case GDK_TOUCH_UPDATE where sequence == current.sequence:
            move(to: point(of: event, in: window))
        case GDK_BUTTON_RELEASE where current.sequence == nil && gdk_button_event_get_button(event) == 1:
            release(at: point(of: event, in: window))
        case GDK_TOUCH_END where sequence == current.sequence:
            release(at: point(of: event, in: window))
        case GDK_TOUCH_CANCEL where sequence == current.sequence, GDK_GRAB_BROKEN:
            // The system took the pointer: no onEnded.
            end()
        default:
            break
        }
    }

    private static func point(of event: OpaquePointer, in window: UnsafeMutablePointer<GtkWidget>) -> DragPress.Point {
        var x = 0.0, y = 0.0, left = 0.0, top = 0.0
        gdk_event_get_position(event, &x, &y)
        gtk_native_get_surface_transform(OpaquePointer(window), &left, &top)
        return (x - left, y - top)
    }

    // MARK: Without a window

    // A gesture's signals with no event, as from a test: it follows its own,
    // and the drag ends with its widget.

    private static func beginAlone(_ target: GTKDragTarget) {
        GTKViewHost.beginDrag(ObjectIdentifier(target), widget: target.widget)
    }

    private static func endAlone(_ target: GTKDragTarget) {
        target.alone = nil
        GTKViewHost.endDrag(ObjectIdentifier(target))
    }

    fileprivate static func beginAlone(_ target: GTKDragTarget, at point: DragPress.Point) {
        guard !target.hasEvent else { return }
        beginAlone(target)
        let press = DragPress(start: point)
        target.alone = press
        for registration in target.registrations {
            press.add(drag(registration, hasClickInside: false, toView: .init()))
        }
    }

    fileprivate static func moveAlone(_ target: GTKDragTarget, by offset: DragPress.Point) {
        if target.alone == nil { beginAlone(target, at: (0, 0)) }
        guard let press = target.alone else { return }
        press.move(to: (press.start.x + offset.x, press.start.y + offset.y))
    }

    fileprivate static func releaseAlone(_ target: GTKDragTarget, by offset: DragPress.Point) {
        guard let press = target.alone else { return }
        _ = press.release(at: (press.start.x + offset.x, press.start.y + offset.y))
        endAlone(target)
    }
}

/// What a press on a control inside a drag means to the drag.
private enum GTKInnerControl {
    /// It takes clicks: a button, a toggle, a menu.
    case click
    /// It takes the whole press: a slider, a text field.
    case press
}

private func gtkInnerControl(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKInnerControl? {
    func isA(_ type: GType) -> Bool {
        g_type_check_instance_is_a(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self), type) != 0
    }
    if gtk_swift_is_label(widget) != 0 {
        return gtk_label_get_selectable(OpaquePointer(widget)) != 0 ? .press : nil
    }
    let presses = [gtk_range_get_type(), gtk_scrollbar_get_type(), gtk_text_get_type(), gtk_text_view_get_type(),
                   gtk_calendar_get_type()]
    if presses.contains(where: isA) { return .press }
    let clicks = [gtk_button_get_type(), gtk_check_button_get_type(), gtk_switch_get_type(), gtk_menu_button_get_type(),
                  gtk_drop_down_get_type(), gtk_expander_get_type(), gtk_list_box_row_get_type()]
    return clicks.contains(where: isA) ? .click : nil
}

// MARK: - Gesture order

private var gtkGestureSequence = 0

/// A number that grows with each gesture view rendered: inner ones render
/// before the ones around them.
func gtkNextGestureSequence() -> Int {
    gtkGestureSequence += 1
    return gtkGestureSequence
}

private let gtkClickGestureKey = "gtk-swift-click-gesture-sequence"

/// Note that a tap or long press gesture was put on `widget`.
func gtkNoteClickGesture(on widget: UnsafeMutablePointer<GtkWidget>) {
    // The innermost one counts.
    guard gtkClickGestureSequence(of: widget) == nil else { return }
    g_object_set_data(gpointer(widget).assumingMemoryBound(to: GObject.self), gtkClickGestureKey,
                      gpointer(bitPattern: gtkNextGestureSequence()))
}

private func gtkClickGestureSequence(of widget: UnsafeMutablePointer<GtkWidget>) -> Int? {
    g_object_get_data(gpointer(widget).assumingMemoryBound(to: GObject.self), gtkClickGestureKey)
        .map { Int(bitPattern: $0) }
}

/// Whether a press on `widget` may still become a drag, of a view around it
/// or inside it: then a tap waits for the release.
func gtkPressMayBecomeDrag(on widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    if GTKDragEvents.press?.drags.isEmpty == false { return true }
    var node: UnsafeMutablePointer<GtkWidget>? = widget
    while let current = node {
        if GTKDragTarget.on(current) != nil { return true }
        node = gtk_widget_get_parent(current)
    }
    return false
}
