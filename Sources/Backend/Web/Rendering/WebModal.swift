import JavaScriptKit
import SwiftOpenUI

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
/// Not while `.interactiveDismissDisabled()` in it is on, nor under another
/// modal: the browser may ask several to close for one Escape.
func webMakeModal(css: String, onEscape: (() -> Void)?) -> JSValue {
    webEnsureModalStyles()
    let modal = document.createElement("dialog")
    let onEscape = onEscape.map { close in
        { if webIsTopModal(modal), !webInteractiveDismissDisabled(in: modal) { close() } }
    }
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

// MARK: - interactiveDismissDisabled

/// On the element of an `.interactiveDismissDisabled(_:)`: its value.
private let webInteractiveDismissAttribute = "data-interactive-dismiss-disabled"
/// Marks a popover's box.
let webPopoverAttribute = "data-popover"
/// Marks the Close button that Web adds to a sheet.
let webModalCloseAttribute = "data-modal-close"

extension InteractiveDismissDisabledView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = webRenderView(content)
        // On the content's own element: an outer one replaces an inner one's.
        _ = element.setAttribute(webInteractiveDismissAttribute, isDisabled ? "true" : "false")
        return element
    }
}

/// Whether the user can't close `presentation`, a modal or a popover's box,
/// as its content is now. The first modifier in it decides, as in SwiftUI;
/// one in a presentation inside it is about that one.
func webInteractiveDismissDisabled(in presentation: JSValue) -> Bool {
    webFirstMarked(webInteractiveDismissAttribute, in: presentation)?
        .getAttribute(webInteractiveDismissAttribute).string == "true"
}

/// The first element with `attribute` in `presentation`, not in a
/// presentation inside it.
private func webFirstMarked(_ attribute: String, in presentation: JSValue) -> JSValue? {
    let marked = presentation.querySelectorAll("[\(attribute)]")
    for index in 0..<Int(marked.length.number ?? 0) {
        let element: JSValue = marked[index]
        if element.closest("dialog[\(webModalAttribute)], [\(webPopoverAttribute)]") == presentation { return element }
    }
    return nil
}

// MARK: - dismissalConfirmationDialog

/// On the element of a `dismissalConfirmationDialog`; its property of the
/// same name shows the question.
private let webDismissalQuestionAttribute = "data-dismissal-question"

/// The sheet around `element` asks before it closes. It looks when it is
/// about to: finding the question beforehand would mean evaluating the
/// content's bodies as part of the presenting view, which would then rebuild
/// for all they read (#463).
func webMarkDismissalQuestion(_ element: JSValue, ask: @escaping () -> Void) {
    _ = element.setAttribute(webDismissalQuestionAttribute, "")
    element.object?[webDismissalQuestionAttribute] = .object(webMakeClosure { _ in
        ask()
        return .undefined
    })
}

/// Show the question in a sheet's content; false if it has none.
func webAskBeforeDismissing(_ sheet: JSValue) -> Bool {
    guard let ask = webFirstMarked(webDismissalQuestionAttribute, in: sheet)?.object?[webDismissalQuestionAttribute].function
    else { return false }
    _ = ask()
    return true
}

/// Web's own Close button on a sheet shows only while the user can close it.
private func webUpdateCloseButton(of modal: JSValue) {
    let button: JSValue = modal.querySelector(":scope > * > [\(webModalCloseAttribute)]")
    guard button.object != nil else { return }
    button.style.object?.display = webInteractiveDismissDisabled(in: modal) ? "none" : "block"
}

/// Whether no other modal is shown over this one (`webShowModals()`'s order).
private func webIsTopModal(_ modal: JSValue) -> Bool {
    let modals = document.querySelectorAll("dialog[\(webModalAttribute)]")
    for index in (0..<Int(modals.length.number ?? 0)).reversed() {
        let other: JSValue = modals[index]
        if (other.getClientRects().length.number ?? 0) > 0 { return other == modal }
    }
    return false
}

/// Show the modals in the page that aren't yet, those later in the page above
/// the earlier ones: an inner sheet is inside its outer one, and an alert
/// comes after the content it's on. Runs after every rebuild.
func webShowModals() {
    let modals = document.querySelectorAll("dialog[\(webModalAttribute)]")
    let count = Int(modals.length.number ?? 0)
    guard count > 0 else { return }
    let focused: JSValue = document.activeElement
    var showsRest = false
    for index in 0..<count {
        let modal: JSValue = modals[index]
        webUpdateCloseButton(of: modal)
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
