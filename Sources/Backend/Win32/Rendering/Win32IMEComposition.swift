import WinSDK
import CWin32
import CWin32Bridge

// MARK: - IME composition across rebuilds (#249)
//
// A full rebuild destroys and recreates every Edit control, which would
// throw away text being composed (Japanese/Chinese input, dead keys). The
// rule, matching SwiftUI: a rebuild keeps the composition. While an Edit is
// composing, its containing hosts treat it as an interaction, as a dragged
// slider does: in-place (narrow path) updates still apply, and a full
// rebuild waits until the composition ends (committed, cancelled, or focus
// lost), then runs once.

/// The composition state of one Edit control.
final class IMECompositionGuard {
    /// The hosts the current composition was begun on; empty when idle.
    private(set) var hosts: [Win32ViewHost] = []
    private(set) var isComposing = false

    func begin(_ hwnd: HWND) {
        guard !isComposing else { return }
        isComposing = true
        hosts = winContainingViewHosts(from: hwnd)
        hosts.forEach { $0.beginInteractiveUpdate() }
    }

    /// End the composition on exactly the hosts it was begun on.
    func end() {
        guard isComposing else { return }
        isComposing = false
        let begun = hosts
        hosts = []
        begun.forEach { $0.endInteractiveUpdate() }
    }
}

let imeCompositionSubclassID: UINT_PTR = 43

/// Install the composition guard on an Edit control.
func installIMECompositionGuard(on hwnd: HWND) {
    let guardState = IMECompositionGuard()
    let ptr = Unmanaged.passRetained(guardState).toOpaque()
    SetWindowSubclass(hwnd, imeCompositionProc, imeCompositionSubclassID,
                      DWORD_PTR(UInt(bitPattern: ptr)))
}

/// The guard on `hwnd`, if it has one.
func imeCompositionGuard(of hwnd: HWND) -> IMECompositionGuard? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, imeCompositionProc, imeCompositionSubclassID, &ref),
          ref != 0 else { return nil }
    return Unmanaged<IMECompositionGuard>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
}

/// Whether `hwnd` is an Edit control with a composition in progress.
func winIsComposing(_ hwnd: HWND) -> Bool {
    imeCompositionGuard(of: hwnd)?.isComposing ?? false
}

private let imeCompositionProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard let hwnd, dwRefData != 0 else {
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
    let state = Unmanaged<IMECompositionGuard>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
    let guardState = state.takeUnretainedValue()

    switch uMsg {
    case UINT(WM_IME_STARTCOMPOSITION):
        guardState.begin(hwnd)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_IME_ENDCOMPOSITION), UINT(WM_KILLFOCUS):
        // Let the control finish first (the result string is already in
        // by WM_IME_ENDCOMPOSITION); the deferred rebuild is posted, so it
        // runs after this message returns.
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        guardState.end()
        return result

    case UINT(WM_NCDESTROY):
        guardState.end()
        RemoveWindowSubclass(hwnd, imeCompositionProc, uIdSubclass)
        state.release()
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}
