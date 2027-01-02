import SwiftOpenUI

/// The drags of the newest render, by the gesture's own id.
var androidDragGestures: [Int64: AndroidDragGesture] = [:]

struct AndroidDragGesture {
    let minimumDistance: Double
    /// The drag is around a tap on the same node.
    let hasTapInside: Bool
    let handlers: DragHandlers
}

/// The ids go on the content's node, the innermost first, so that the content
/// lays out as without them. `.disabled` turns them off.
extension DragGestureView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let id = androidCurrentNodeId()
        let node = androidRenderView(content)
        guard getCurrentEnvironment().isEnabled else { return node }
        node.props["drags"] = [node.props["drags"], "\(id)"].compactMap { $0 }.joined(separator: ",")
        androidDragGestures[id] = AndroidDragGesture(
            minimumDistance: minimumDistance,
            hasTapInside: node.props["taps"] != nil || node.props["longPress"] != nil,
            handlers: DragHandlers(onChanged: onChanged.map { androidBindingRenderEnvironment($0) },
                                   onEnded: onEnded.map { androidBindingRenderEnvironment($0) })
        )
        return node
    }
}

/// The finger on the screen, and the drags under it. Kotlin sends its events,
/// in logical points; the rules are the core's.
enum AndroidDrag {
    private(set) static var press: DragPress?
    /// Whether a drag took the press, also after its end: then it's no tap.
    private(set) static var tookPress = false
    /// Whether the press isn't to scroll a view around it: one that moves
    /// farther than a drag's usual distance may be either.
    private(set) static var holdsScrolling = false

    /// A drag under the finger, the innermost first. The first one begins the
    /// press. `origin` is its view's top left; `hasClickInside`, whether a
    /// view between it and the finger takes a tap.
    static func add(_ id: Int64, isFirst: Bool, at point: DragPress.Point, origin: DragPress.Point,
                    hasClickInside: Bool) {
        if isFirst { cancel() }
        guard let drag = androidDragGestures[id] else { return }
        let press = press ?? DragPress(start: point)
        if self.press == nil { holdsScrolling = drag.minimumDistance <= 10 }
        self.press = press
        press.add(DragPress.Drag(
            minimumDistance: drag.minimumDistance, hasClickInside: hasClickInside || drag.hasTapInside, origin: origin,
            // A node keeps its id, so these are the newest render's.
            handlers: DragHandlers(onChanged: { androidDragGestures[id]?.handlers.onChanged?($0) },
                                   onEnded: { androidDragGestures[id]?.handlers.onEnded?($0) })
        ))
        tookPress = press.active != nil
    }

    static func move(to point: DragPress.Point) {
        press?.move(to: point)
        tookPress = press?.active != nil
    }

    static func release(at point: DragPress.Point) {
        let press = press
        cancel()
        tookPress = press?.release(at: point) ?? false
    }

    /// The system took the finger, or a view around began to scroll.
    static func cancel() {
        press = nil
        tookPress = false
        holdsScrolling = false
    }
}
