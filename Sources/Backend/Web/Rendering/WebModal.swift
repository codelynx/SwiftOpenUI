import JavaScriptKit

// Sheets, covers, alerts and confirmation dialogs are `<dialog>` elements
// opened with showModal(). The browser draws those in its top layer, so an
// ancestor's transform, opacity, filter or clip-path doesn't move, fade, clip
// or cover them, while the element keeps its place in the DOM, inside the
// presenting view, which focus, scroll offsets and hosts depend on.

/// Marks a modal's `<dialog>`.
private let webModalAttribute = "data-modal"

/// Fills the window, without the browser's own look for a `<dialog>`, and
/// doesn't inherit what hides the presenting view or its clicks.
let webModalCSS = "display: block; position: fixed; inset: 0; width: 100%; height: 100%; max-width: none; max-height: none; "
    + "margin: 0; padding: 0; border: none; outline: none; box-sizing: border-box; color: inherit; "
    + "visibility: visible; pointer-events: auto; "

/// A modal, shown once it's in the page. `onEscape` runs for the Escape key
/// (or another close request); the modal stays until a rebuild removes it.
func webMakeModal(css: String, onEscape: (() -> Void)?) -> JSValue {
    webEnsureModalStyles()
    let modal = document.createElement("dialog")
    modal.style = .string(webModalCSS + css)
    _ = modal.setAttribute(webModalAttribute, "")
    _ = modal.setAttribute("tabindex", "-1")

    _ = modal.addEventListener("cancel", webMakeClosure { args in
        // A file input's cancel event bubbles here too.
        guard args[0].target == modal else { return .undefined }
        _ = args[0].preventDefault()
        onEscape?()
        return .undefined
    })
    // The browser closes a modal without asking on a second Escape in a row.
    // Show it again: only the binding closes it.
    _ = modal.addEventListener("close", webMakeClosure { args in
        guard args[0].target == modal, modal.isConnected.boolean == true, modal.open.boolean != true else {
            return .undefined
        }
        webShowModals()
        // Still closed: its tab was hidden, not Escape.
        if modal.open.boolean == true { onEscape?() }
        return .undefined
    })
    webScheduleShowModals()
    return modal
}

/// Show the modals in the page that aren't yet, those later in the page above
/// the earlier ones: an inner sheet is inside its outer one, and an alert
/// comes after the content it's on.
func webShowModals() {
    let modals = document.querySelectorAll("dialog[\(webModalAttribute)]")
    let count = Int(modals.length.number ?? 0)
    guard count > 0 else { return }
    let focused: JSValue = document.activeElement
    var showsRest = false
    for index in 0..<count {
        let modal: JSValue = modals[index]
        // In a hidden tab it has no box: shown, it would block the page unseen.
        let isRendered = (modal.getClientRects().length.number ?? 0) > 0
        let isOpen = modal.open.boolean == true
        if isOpen, showsRest || !isRendered { _ = modal.close() }
        if isRendered, showsRest || !isOpen {
            // showModal() focuses the first control it can. A rebuild shows
            // the modal again, and must not pull focus into a field: with
            // the content inert for the moment, the modal itself takes it.
            let content: JSValue = modal.firstElementChild
            if content.object != nil { content.inert = .boolean(true) }
            _ = modal.showModal()
            if content.object != nil { content.inert = .boolean(false) }
            showsRest = true
        }
    }
    if showsRest, focused.object != nil, focused != document.activeElement,
       focused.closest("dialog[\(webModalAttribute)]").object != nil {
        _ = focused.focus()
    }
}

private var _webShowModalsScheduled = false
private let _webShowModalsClosure = JSClosure { _ in
    _webShowModalsScheduled = false
    webShowModals()
    return .undefined
}

/// `webShowModals()` once the current event is handled and what it built is
/// in the page, before the browser draws.
func webScheduleShowModals() {
    guard !_webShowModalsScheduled else { return }
    _webShowModalsScheduled = true
    _ = JSObject.global.queueMicrotask!(_webShowModalsClosure)
}

private var _webModalStylesInstalled = false

private func webEnsureModalStyles() {
    guard !_webModalStylesInstalled else { return }
    _webModalStylesInstalled = true
    let style = document.createElement("style")
    // The modal draws its own backdrop.
    style.textContent = .string("dialog[\(webModalAttribute)]::backdrop { background: none; }")
    _ = document.head.appendChild(style)
}
