import JavaScriptKit
import SwiftOpenUI

// @FocusState on Web (#276): a field's DOM focus and blur reach the view.
//
// - Core's `FocusStateStorage.setValue` only stores a change the DOM
//   reports; it schedules no rebuild, because on other backends a rebuild
//   loses native focus. Web restores focus after a rebuild, so it rebuilds
//   the owning host here.
// - A focus change from code schedules a rebuild in core, but the host's
//   unchanged-inputs skip can't see `FocusStateStorage` (it isn't
//   generation-tracked) and drops it. So these rebuilds are full rebuilds.
// - Removing a focused element (a rebuild's teardown) fires `blur`. A blur
//   is applied only once the current task has finished, and only if the
//   field really lost focus.

/// Rebuild the host that owns `storage`, building the body even though no
/// tracked input changed.
func webRebuildForFocusChange<Value>(_ storage: FocusStateStorage<Value>) {
    (storage.host as? WebViewHost)?.scheduleFullRebuild()
}

/// Store a focus change the DOM reported; rebuild the owning host if the
/// value changed. A rebuild that restores focus reports the same value, so
/// it doesn't rebuild again.
func webApplyDOMFocusChange<Value>(_ storage: FocusStateStorage<Value>, _ newValue: Value?) {
    let before = storage.value
    storage.setValue(newValue)
    if storage.value != before { webRebuildForFocusChange(storage) }
}

/// Whether a field's `blur`, checked after the task that fired it, means
/// the field lost focus.
/// - Parameters:
///   - fieldConnected: the field is still in the document.
///   - fieldFocused: the field has focus again.
///   - otherElementFocused: some element other than the body has focus.
///
/// A field removed by a rebuild whose focus moved to its replacement keeps
/// its focus state; a removed field whose focus went nowhere loses it.
func webBlurLosesFocus(fieldConnected: Bool, fieldFocused: Bool, otherElementFocused: Bool) -> Bool {
    if fieldFocused { return false }
    if fieldConnected { return true }
    return !otherElementFocused
}

/// Run `action` when `field` loses focus, decided after the current task
/// (see `webBlurLosesFocus`).
func webOnFocusLoss(of field: JSValue, _ action: @escaping () -> Void) {
    let blurHandler = webMakeClosure { _ in
        let check = webMakeClosure { _ in
            let active: JSValue = document.activeElement
            let body: JSValue = document.body
            let loses = webBlurLosesFocus(
                fieldConnected: field.isConnected.boolean == true,
                fieldFocused: active == field,
                otherElementFocused: active.object != nil && active != body)
            if loses { action() }
            return .undefined
        }
        _ = JSObject.global.queueMicrotask!(check)
        return .undefined
    }
    _ = field.addEventListener("blur", blurHandler)
}
