import Foundation

/// A press of the pointer, from down to up, and the drags it may become: the
/// same rules on every backend, which only sends the pointer's events.
///
/// The rules are SwiftUI's, as measured
/// (docs/proposals/canvas-gradients-drag-gesture.md): the innermost drag goes
/// first, one around it gets only what that leaves, and a tap or a button
/// inside keeps its click until the pointer has moved.
///
/// It doesn't depend on the native views: a rebuild may replace them while it
/// goes on.
public final class DragPress {
    /// A point in the backend's own units, such as pixels of the screen.
    public typealias Point = (x: Double, y: Double)

    /// A `DragGestureView` under the pointer.
    public final class Drag {
        public let minimumDistance: Double
        /// Something between the pointer and this view takes a click.
        public let hasClickInside: Bool
        /// The view's top left as the press began: a drag keeps its
        /// coordinates if the view moves.
        public let origin: Point
        /// Which view it is, to find it again when it's rendered anew.
        public let place: DragPlace?
        /// The newest render's.
        public fileprivate(set) var handlers: DragHandlers
        /// The newest native view, if the backend needs it; it may be gone.
        public fileprivate(set) var view: Any?

        public init(minimumDistance: Double, hasClickInside: Bool = false, origin: Point,
                    place: DragPlace? = nil, handlers: DragHandlers, view: Any? = nil) {
            self.minimumDistance = minimumDistance
            self.hasClickInside = hasClickInside
            self.origin = origin
            self.place = place
            self.handlers = handlers
            self.view = view
        }

        /// How far the pointer must move, in logical points, for this drag to
        /// begin.
        var threshold: Double { hasClickInside ? max(minimumDistance, 5) : minimumDistance }
    }

    public let start: Point
    /// The backend's units in one logical point.
    public let scale: Double
    /// The innermost first.
    public private(set) var drags: [Drag] = []
    /// The one that took the press.
    public private(set) var active: Drag?
    private var last: Point

    public init(start: Point, scale: Double = 1) {
        self.start = start
        self.scale = scale
        last = start
    }

    /// Add the next drag outward from the pointer.
    public func add(_ drag: Drag) {
        guard active == nil else { return }
        drags.append(drag)
        if drags.count == 1, drag.threshold <= 0 {
            active = drag
            drag.handlers.onChanged?(value(drag, at: start))
        }
    }

    public func move(to point: Point) {
        // A system may send a move at the same point after a rebuild. Calling
        // onChanged for it would rebuild again, without end.
        guard point != last else { return }
        last = point
        if active == nil, let drag = drags.first, distance(to: point) >= drag.threshold {
            active = drag
            // It would have begun with the press.
            if drag.minimumDistance <= 0 { drag.handlers.onChanged?(value(drag, at: start)) }
        }
        if let active { active.handlers.onChanged?(value(active, at: point)) }
    }

    /// Returns whether a drag took the press: then it's no click.
    public func release(at point: Point) -> Bool {
        if let active {
            active.handlers.onEnded?(value(active, at: point))
            return true
        }
        for (index, drag) in drags.enumerated() {
            if distance(to: point) >= drag.threshold {
                // The innermost one moved far enough only with the release:
                // SwiftUI calls no onChanged then.
                if index > 0 || drag.hasClickInside { drag.handlers.onChanged?(value(drag, at: point)) }
                drag.handlers.onEnded?(value(drag, at: point))
                return true
            }
            if drag.hasClickInside { return false }
        }
        return false
    }

    /// The view at `place` was rendered again: call its new handlers.
    public func update(_ place: DragPlace, with handlers: DragHandlers, view: Any? = nil) {
        for drag in drags where drag.place == place {
            drag.handlers = handlers
            drag.view = view
        }
    }

    private func distance(to point: Point) -> Double {
        hypot(point.x - start.x, point.y - start.y) / scale
    }

    private func value(_ drag: Drag, at point: Point) -> DragGestureValue {
        DragGestureValue(
            startLocation: (x: (start.x - drag.origin.x) / scale, y: (start.y - drag.origin.y) / scale),
            location: (x: (point.x - drag.origin.x) / scale, y: (point.y - drag.origin.y) / scale),
            translation: (width: (point.x - start.x) / scale, height: (point.y - start.y) / scale))
    }
}

/// What a `DragGestureView` calls, bound to the environment it was rendered in.
public struct DragHandlers {
    public var onChanged: ((DragGestureValue) -> Void)?
    public var onEnded: ((DragGestureValue) -> Void)?

    public init(onChanged: ((DragGestureValue) -> Void)? = nil, onEnded: ((DragGestureValue) -> Void)? = nil) {
        self.onChanged = onChanged
        self.onEnded = onEnded
    }
}

/// A view's place in the window, the same one when it's rendered again.
///
/// A backend renders a drag's content one step further down the path
/// (`withViewPathComponent(.child(0))`). Otherwise a drag around another one
/// has the same place if an `AnyView` between them hides their types.
public struct DragPlace: Equatable {
    /// What its host keeps from build to build.
    public let lifecycle: AnyObject
    public let identity: ViewIdentity

    public init(lifecycle: AnyObject, identity: ViewIdentity) {
        self.lifecycle = lifecycle
        self.identity = identity
    }

    public static func == (a: DragPlace, b: DragPlace) -> Bool {
        a.lifecycle === b.lifecycle && a.identity == b.identity
    }
}
