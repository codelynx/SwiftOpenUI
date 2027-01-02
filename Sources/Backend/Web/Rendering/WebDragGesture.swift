import Foundation
import JavaScriptKit
import SwiftOpenUI

// What a press becomes is the core's `DragPress`; here are the browser's
// events for it.

/// The place in the page of the view of `type` being rendered; nil outside a
/// pass. A host's lifecycle stays when its parent builds the host anew.
private func webDragPlace(_ type: Any.Type) -> DragPlace? {
    WebViewHost.currentBuilding.map {
        DragPlace(lifecycle: $0.lifecycle, identity: ViewIdentity(path: currentViewPath, type: type))
    }
}

// MARK: - Pointer events

/// On the element of an `.onTapGesture`.
let webTapAttribute = "data-swift-tap"

/// The press in progress and the events that make it. They're the
/// document's, so they arrive wherever the pointer goes and also when the
/// pressed element is replaced.
private enum WebDragEvents {
    static var press: DragPress?
    private static var pointer = 0.0
    /// The pointerdown event that began the press: each view it reaches adds
    /// its drag.
    private static var downTime = 0.0
    private static var suppressesClick = false
    private static var isInstalled = false

    /// The press that `event`, a pointerdown, belongs to. Nil for another
    /// button, or a second finger during a press.
    static func press(for event: JSValue) -> DragPress? {
        guard event.button.number == 0 else { return nil }
        let id = event.pointerId.number ?? 0, time = event.timeStamp.number ?? 0
        if let press {
            guard id == pointer else { return nil }
            if time == downTime { return press }
        }
        install()
        let new = DragPress(start: point(event))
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
        let element = withViewPathComponent(.child(0)) { webRenderView(content) }  // see DragPlace
        if webIsDisabled() { return element }

        let handlers = DragHandlers(onChanged: onChanged.map(webBindingHost),
                                       onEnded: onEnded.map(webBindingHost))
        let place = webDragPlace(Self.self)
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
