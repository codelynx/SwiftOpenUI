import WinSDK
import SwiftOpenUI

// MARK: - Input keys (#291)
//
// A text input rendered in a pass is keyed by the pass's lifecycle and its
// identity (`InputKey`). Across a full rebuild, the focus and each Edit's
// selection go back to the control with the same key, not to the control
// at the same index among controls of its class. A control without a key
// (rendered outside a pass), or a key two new controls share, falls back to
// the index. See docs/proposals/focus-restore-by-identity.md.

/// The keys of the text inputs, by window. Render thread only. An entry is
/// set or cleared whenever a keyed kind of control is created, and dead
/// windows' entries are dropped after each rebuild's restore.
private var win32InputKeys: [HWND: InputKey] = [:]

/// Key `hwnd`, a text input of `type` just created, by its identity in the
/// current pass; outside a pass, clear any key its handle had.
func win32KeyInput(_ hwnd: HWND, _ type: Any.Type) {
    guard let lifecycle = win32CurrentPassLifecycle(),
          let identity = lifecycle.recorder.record(type) else {
        win32InputKeys[hwnd] = nil
        return
    }
    win32InputKeys[hwnd] = InputKey(owner: lifecycle, identity: identity)
}

/// The key of `hwnd`, if it's a keyed text input.
func win32InputKey(of hwnd: HWND) -> InputKey? {
    win32InputKeys[hwnd]
}

/// The one live control under `parent` keyed `key`: nil when there's none
/// or more than one (two views claimed one identity).
func win32Input(keyed key: InputKey, under parent: HWND) -> (found: HWND?, ambiguous: Bool) {
    let matches = win32InputKeys.filter { entry in
        entry.value.matches(key) && IsWindow(entry.key) && IsChild(parent, entry.key)
    }
    return (matches.count == 1 ? matches.first!.key : nil, matches.count > 1)
}

/// Drop the keys of windows that are gone.
func win32PruneInputKeys() {
    for hwnd in Array(win32InputKeys.keys) where !IsWindow(hwnd) {
        win32InputKeys[hwnd] = nil
    }
}
