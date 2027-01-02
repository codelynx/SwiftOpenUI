import Foundation
import JavaScriptKit
import SwiftOpenUI

// MARK: - One press

/// A press of the pointer, from down to up, and the drags it may become.
///
/// The rules are SwiftUI's, as measured
/// (docs/proposals/canvas-gradients-drag-gesture.md): the innermost drag goes
/// first, one around it gets only what that leaves, and a tap or a button
/// inside keeps its click until the pointer has moved.
///
/// It doesn't depend on the elements: they may be replaced while it goes on.
final class WebDragPress {
    /// A `DragGestureView` under the pointer.
    final class Drag {
        let minimumDistance: Double
        /// Something between the pointer and this view takes a click.
        let hasClickInside: Bool
        /// The view's top left in client coordinates, as the press began: a
        /// drag keeps its coordinates if the view moves.
        let origin: (x: Double, y: Double)
        /// Which view it is, to find it again when it's rendered anew.
        let place: WebDragPlace?
        /// The newest render's.
        var handlers: WebDragHandlers

        init(minimumDistance: Double, hasClickInside: Bool = false, origin: (x: Double, y: Double),
             place: WebDragPlace? = nil, handlers: WebDragHandlers) {
            self.minimumDistance = minimumDistance
            self.hasClickInside = hasClickInside
            self.origin = origin
            self.place = place
            self.handlers = handlers
        }

        /// How far the pointer must move for this drag to begin.
        var threshold: Double { hasClickInside ? max(minimumDistance, 5) : minimumDistance }
    }

    private let start: (x: Double, y: Double)
    /// The innermost first.
    private var drags: [Drag] = []
    private var active: Drag?

    init(start: (x: Double, y: Double)) { self.start = start }

    /// Add the next drag outward from the pointer.
    func add(_ drag: Drag) {
        guard active == nil else { return }
        drags.append(drag)
        if drags.count == 1, drag.threshold <= 0 {
            active = drag
            drag.handlers.onChanged?(value(drag, at: start))
        }
    }

    func move(to point: (x: Double, y: Double)) {
        if active == nil, let drag = drags.first, distance(to: point) >= drag.threshold {
            active = drag
            // It would have begun with the press.
            if drag.minimumDistance <= 0 { drag.handlers.onChanged?(value(drag, at: start)) }
        }
        if let active { active.handlers.onChanged?(value(active, at: point)) }
    }

    /// Returns whether a drag took the press: then it's no click.
    func release(at point: (x: Double, y: Double)) -> Bool {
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
    func update(_ place: WebDragPlace, with handlers: WebDragHandlers) {
        for drag in drags where drag.place == place { drag.handlers = handlers }
    }

    private func distance(to point: (x: Double, y: Double)) -> Double {
        hypot(point.x - start.x, point.y - start.y)
    }

    private func value(_ drag: Drag, at point: (x: Double, y: Double)) -> DragGestureValue {
        webDragGestureValue(startClient: start, client: point, elementOrigin: drag.origin)
    }
}

struct WebDragHandlers {
    var onChanged: ((DragGestureValue) -> Void)?
    var onEnded: ((DragGestureValue) -> Void)?
}

/// A view's place in the page. A host's lifecycle stays when its parent
/// builds the host anew.
struct WebDragPlace: Equatable {
    let lifecycle: WebLifecycle
    let identity: ViewIdentity

    /// That of the view of `type` being rendered; nil outside a pass.
    static func current(_ type: Any.Type) -> WebDragPlace? {
        WebViewHost.currentBuilding.map {
            WebDragPlace(lifecycle: $0.lifecycle, identity: ViewIdentity(path: currentViewPath, type: type))
        }
    }

    static func == (a: WebDragPlace, b: WebDragPlace) -> Bool {
        a.lifecycle === b.lifecycle && a.identity == b.identity
    }
}

/// A drag value in the dragged element's local space, as SwiftUI and the
/// GTK4/Win32 backends report it. Pointer events give client (viewport)
/// coordinates; `elementOrigin` is the element's top-left in the same space.
/// `translation` doesn't depend on the origin.
func webDragGestureValue(
    startClient: (x: Double, y: Double),
    client: (x: Double, y: Double),
    elementOrigin: (x: Double, y: Double)
) -> DragGestureValue {
    DragGestureValue(
        startLocation: (x: startClient.x - elementOrigin.x, y: startClient.y - elementOrigin.y),
        location: (x: client.x - elementOrigin.x, y: client.y - elementOrigin.y),
        translation: (width: client.x - startClient.x, height: client.y - startClient.y)
    )
}

// MARK: - Pointer events

/// On the element of an `.onTapGesture`.
let webTapAttribute = "data-swift-tap"

/// The press in progress and the events that make it. They're the
/// document's, so they arrive wherever the pointer goes and also when the
/// pressed element is replaced.
private enum WebDragEvents {
    static var press: WebDragPress?
    private static var pointer = 0.0
    /// The pointerdown event that began the press: each view it reaches adds
    /// its drag.
    private static var downTime = 0.0
    private static var suppressesClick = false
    private static var isInstalled = false

    /// The press that `event`, a pointerdown, belongs to. Nil for another
    /// button, or a second finger during a press.
    static func press(for event: JSValue) -> WebDragPress? {
        guard event.button.number == 0 else { return nil }
        let id = event.pointerId.number ?? 0, time = event.timeStamp.number ?? 0
        if let press {
            guard id == pointer else { return nil }
            if time == downTime { return press }
        }
        install()
        let new = WebDragPress(start: point(event))
        press = new
        pointer = id
        downTime = time
        return new
    }

    private static func point(_ event: JSValue) -> (x: Double, y: Double) {
        (event.clientX.number ?? 0, event.clientY.number ?? 0)
    }

    /// Kept for the page's life: they do nothing without a press.
    private static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        func listen(_ name: String, capture: Bool = false, _ body: @escaping (JSValue) -> Void) {
            let closure = JSClosure { args in
                body(args[0])
                return .undefined
            }
            closures.append(closure)
            _ = JSObject.global.document.addEventListener(name, closure, capture)
        }
        listen("pointermove") { event in
            guard let press, event.pointerId.number == pointer else { return }
            // The release got lost, for example to a dialog of the browser.
            guard event.buttons.number != 0 else { return self.press = nil }
            press.move(to: point(event))
        }
        listen("pointerup") { event in
            guard let press, event.pointerId.number == pointer else { return }
            self.press = nil
            guard press.release(at: point(event)) else { return }
            // The browser sends the click of this release right after it.
            suppressesClick = true
            _ = JSObject.global.setTimeout!(endSuppression, 0)
        }
        listen("pointercancel") { event in
            if event.pointerId.number == pointer { press = nil }
        }
        listen("click", capture: true) { event in
            guard suppressesClick else { return }
            suppressesClick = false
            _ = event.stopPropagation()
            _ = event.preventDefault()
        }
    }
    private static var closures: [JSClosure] = []
    private static let endSuppression = JSClosure { _ in
        suppressesClick = false
        return .undefined
    }
}

/// What a press on a control inside a drag means to the drag.
private enum WebInnerControl {
    /// It takes clicks: a button, a link, a tap gesture.
    case click
    /// It takes the whole press: a slider, a text field.
    case press
}

private func webInnerControl(_ element: JSValue) -> WebInnerControl? {
    switch element.tagName.string?.uppercased() {
    case "BUTTON", "A", "LABEL", "SUMMARY":
        return .click
    case "INPUT":
        let clicks = ["checkbox", "radio", "button", "submit"]
        return clicks.contains(element.type.string ?? "") ? .click : .press
    case "SELECT", "TEXTAREA":
        return .press
    default:
        return nil
    }
}

extension DragGestureView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = webRenderView(content)
        if webIsDisabled() { return element }

        let handlers = WebDragHandlers(onChanged: onChanged.map(webBindingHost),
                                       onEnded: onEnded.map(webBindingHost))
        let place = WebDragPlace.current(Self.self)
        if let place { WebDragEvents.press?.update(place, with: handlers) }

        let minimumDistance = self.minimumDistance
        // A tap gesture on the same element, if it's inside this one.
        let hasTap = element.hasAttribute(webTapAttribute).boolean ?? false
        let downHandler = webMakeClosure { args in
            let event = args[0]
            var hasClickInside = hasTap
            var node: JSValue = event.target
            while node.object != nil {
                let isSelf = node == element
                switch webInnerControl(node) {
                case .press: return .undefined
                case .click: hasClickInside = true
                case nil:
                    if !isSelf, node.hasAttribute(webTapAttribute).boolean == true { hasClickInside = true }
                }
                if isSelf { break }
                node = node.parentElement as JSValue
            }
            guard let press = WebDragEvents.press(for: event) else { return .undefined }
            let rect = element.getBoundingClientRect()
            press.add(.init(minimumDistance: minimumDistance, hasClickInside: hasClickInside,
                            origin: (rect.left.number ?? 0, rect.top.number ?? 0),
                            place: place, handlers: handlers))
            return .undefined
        }
        _ = element.addEventListener("pointerdown", downHandler)

        // Prevent default drag behavior
        _ = element.style.setProperty("touch-action", "none")
        _ = element.style.setProperty("user-select", "none")
        _ = element.style.setProperty("-webkit-user-select", "none")

        return element
    }
}

/// `action` as `webMakeClosure` runs one: with the environment and the host
/// it was rendered in.
private func webBindingHost(_ action: @escaping (DragGestureValue) -> Void) -> (DragGestureValue) -> Void {
    let bound = webBindingRenderEnvironment(action)
    return { [weak host = WebViewHost.currentRebuilding] value in
        if let host {
            WebViewHost.withHost(host) { bound(value) }
        } else {
            bound(value)
        }
    }
}
