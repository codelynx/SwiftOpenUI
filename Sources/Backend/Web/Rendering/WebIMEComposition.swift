import JavaScriptKit

// MARK: - IME composition across rebuilds (#249)
//
// A full rebuild replaces every element, which would throw away text being
// composed (Japanese/Chinese input, dead keys): the browser ends a
// composition when its element leaves the DOM. Each keystroke of a
// composition fires `input`, which writes the binding and schedules a
// rebuild, so without this a composition breaks after every key. The rule,
// matching SwiftUI: a rebuild keeps the composition. While a field is
// composing, its containing hosts treat it as an interaction, as a dragged
// slider does: a rebuild waits until the composition ends (committed,
// cancelled, focus lost, or the field removed), then runs once.

/// What an interaction defers: a host's interactive update.
protocol WebInteractiveUpdating: AnyObject {
    func beginInteractiveUpdate()
    func endInteractiveUpdate()
}

extension WebViewHost: WebInteractiveUpdating {}

/// An interaction whose element rebuilds mustn't replace: a text field's
/// composition, a slider's drag.
final class WebInteraction {
    /// The hosts the current interaction was begun on; empty when idle.
    private(set) var hosts: [any WebInteractiveUpdating] = []
    private(set) var isActive = false

    /// Begin on `hosts`. A second start before an end changes nothing, so
    /// one end balances any number of starts.
    func begin(on hosts: [any WebInteractiveUpdating]) {
        guard !isActive else { return }
        isActive = true
        self.hosts = hosts
        hosts.forEach { $0.beginInteractiveUpdate() }
    }

    /// End the interaction on exactly the hosts it was begun on.
    func end() {
        guard isActive else { return }
        isActive = false
        let begun = hosts
        hosts = []
        begun.forEach { $0.endInteractiveUpdate() }
    }
}

/// Set on a field while it composes.
let webIMEComposingAttribute = "data-ime-composing"

/// Fields composing now, to end a composition whose field was removed
/// without a blur (Chrome fires none for a removed focused element).
private var _webComposingFields: [(guardState: WebInteraction, element: JSValue)] = []

/// Keep a composition in `element` (an `<input>` or `<textarea>`) across
/// its hosts' rebuilds.
func webInstallIMECompositionGuard(on element: JSValue) {
    let guardState = WebInteraction()
    let start = webMakeClosure { _ in
        guard !guardState.isActive else { return .undefined }
        guardState.begin(on: webContainingViewHosts(of: element))
        _ = element.setAttribute(webIMEComposingAttribute, "")
        _webComposingFields.append((guardState, element))
        return .undefined
    }
    let end = webMakeClosure { _ in
        webEndComposition(guardState, element: element)
        return .undefined
    }
    _ = element.addEventListener("compositionstart", start)
    _ = element.addEventListener("compositionend", end)
    _ = element.addEventListener("blur", end)
}

private func webEndComposition(_ guardState: WebInteraction, element: JSValue) {
    guard guardState.isActive else { return }
    _webComposingFields.removeAll { $0.guardState === guardState }
    _ = element.removeAttribute(webIMEComposingAttribute)
    guardState.end()
}

/// End the composition of every field no longer in the document, so its
/// hosts don't wait for it forever.
func webEndDetachedCompositions() {
    for field in _webComposingFields where field.element.isConnected.boolean != true {
        webEndComposition(field.guardState, element: field.element)
    }
}

/// True when `element` is composing.
func webIsComposing(_ element: JSValue) -> Bool {
    guard element.hasAttribute.function != nil else { return false }
    return element.hasAttribute(webIMEComposingAttribute).boolean == true
}
