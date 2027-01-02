import SwiftOpenUI
import WinSDK
import CWin32

// Layered child windows (WS_EX_LAYERED on a WS_CHILD) let a window and
// everything in it, native controls included, be drawn with an alpha.
// Windows allows them when the executable's PE header says subsystem
// version 6.2 (Windows 8) or later; SwiftPM's lld writes 6.0 unless the
// target links with `-Xlinker /SUBSYSTEM:CONSOLE,6.02` (Package.swift's
// `win32SubsystemLinkerSettings`). Effects that need them check
// `win32LayeredChildrenSupported` and fall back without them.
// See docs/proposals/win32-native-control-effects.md.

/// The probe's answer; tests set it to try both cases.
var layeredChildrenProbe: Bool?

/// Whether this process can create layered child windows. Probed once,
/// by creating a hidden window with a layered child. UI thread only.
var win32LayeredChildrenSupported: Bool {
    if let known = layeredChildrenProbe { return known }
    let supported = probeLayeredChildren()
    layeredChildrenProbe = supported
    return supported
}

private func probeLayeredChildren() -> Bool {
    let hInstance = GetModuleHandleW(nil)
    let className = Array("SwiftUILayeredProbe".utf16) + [0]
    return className.withUnsafeBufferPointer { name -> Bool in
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = hInstance
        wc.lpszClassName = name.baseAddress
        RegisterClassExW(&wc)  // fails harmlessly if already registered
        guard let parent = CreateWindowExW(0, name.baseAddress, nil, DWORD(WS_POPUP),
                                           0, 0, 1, 1, nil, nil, hInstance, nil) else { return false }
        defer { DestroyWindow(parent) }
        guard let child = CreateWindowExW(DWORD(WS_EX_LAYERED), name.baseAddress, nil, DWORD(WS_CHILD),
                                          0, 0, 1, 1, parent, nil, hInstance, nil) else { return false }
        return SetLayeredWindowAttributes(child, 0, 255, DWORD(LWA_ALPHA))
    }
}

// MARK: - Fading a window

/// The `.opacity` fades applied to one layered window, outermost last.
/// The window's alpha is their product; animated ones move on a timer.
final class Win32LayeredFade {
    struct Fade {
        var start: Float
        var target: Float
        var current: Float
        var duration: Float = 0
        var curve: Animation.Curve = .easeInOut
        var startTime: DWORD = 0
        var running: Bool { current != target && duration > 0 }
    }
    let hwnd: HWND
    var fades: [Fade] = []
    var alpha: Float { fades.reduce(1) { $0 * $1.current } }

    init(hwnd: HWND) { self.hwnd = hwnd }

    func apply() {
        let byte = BYTE(max(0, min(255, (alpha * 255).rounded())))
        SetLayeredWindowAttributes(hwnd, 0, byte, DWORD(LWA_ALPHA))
    }

    fileprivate func tick() {
        let now = GetTickCount()
        for i in fades.indices where fades[i].running {
            let raw = min(Float(now &- fades[i].startTime) / 1000 / fades[i].duration, 1)
            let t = applyEasing(raw, curve: fades[i].curve)
            fades[i].current = raw >= 1 ? fades[i].target
                : fades[i].start + (fades[i].target - fades[i].start) * t
        }
        apply()
        if !fades.contains(where: \.running) { KillTimer(hwnd, layeredFadeTimerID) }
    }
}

private let layeredFadeTimerID: UINT_PTR = 9700
private let layeredFadeSubclassID: UINT_PTR = 0x4641_4445  // "FADE"
private var layeredFades: [HWND: Win32LayeredFade] = [:]

/// The fades on `hwnd`, if any. UI thread only.
func win32LayeredFade(_ hwnd: HWND) -> Win32LayeredFade? { layeredFades[hwnd] }

/// Draws `hwnd` and everything in it, native controls included, at
/// `opacity`. With `from` (the value of the last pass) and an animation,
/// fades from it, starting now. Nested `.opacity` on the same window
/// multiply. Content in a lifted layer fades where it's drawn, the lifted
/// window. Needs `win32LayeredChildrenSupported`.
func win32FadeWindow(_ hwnd: HWND, to opacity: Float, from: Float?, animation: Animation?) {
    let window = win32LiftedLayer(placeholder: hwnd)?.lifted ?? hwnd
    let exStyle = win32_GetWindowLongPtrW(window, GWL_EXSTYLE)
    if exStyle & LONG_PTR(WS_EX_LAYERED) == 0 {
        win32_SetWindowLongPtrW(window, GWL_EXSTYLE, exStyle | LONG_PTR(WS_EX_LAYERED))
    }
    let state: Win32LayeredFade
    if let existing = layeredFades[window] {
        state = existing
    } else {
        state = Win32LayeredFade(hwnd: window)
        layeredFades[window] = state
        SetWindowSubclass(window, layeredFadeProc, layeredFadeSubclassID, 0)
    }
    var fade = Win32LayeredFade.Fade(start: opacity, target: opacity, current: opacity)
    if let animation, animation.duration > 0, let from, from != opacity {
        fade = .init(start: from, target: opacity, current: from, duration: Float(animation.duration),
                     curve: animation.curve, startTime: GetTickCount())
    }
    state.fades.append(fade)
    state.apply()
    if fade.running { SetTimer(window, layeredFadeTimerID, 16, nil) }
}

private let layeredFadeProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case UINT(WM_TIMER) where wParam == WPARAM(layeredFadeTimerID):
        if let hwnd { layeredFades[hwnd]?.tick() }
        return 0
    case UINT(WM_NCDESTROY):
        if let hwnd {
            KillTimer(hwnd, layeredFadeTimerID)
            layeredFades[hwnd] = nil
        }
        RemoveWindowSubclass(hwnd, layeredFadeProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}
