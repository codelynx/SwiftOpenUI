import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - Blur over native controls
// (docs/proposals/win32-native-control-effects.md, phase 3)
//
// Native controls can't draw blurred. Their subtree stays live in a lifted
// window that is layered at alpha 1: practically invisible, but still
// hit-tested, so clicks, focus and typing reach the real controls. A
// snapshot of it (WM_PRINT, about 1 ms) is blurred with a 3-radius margin
// and pushed to the lifted layer's see-through halo. Every window in the
// subtree asks for a new snapshot when it paints; requests are coalesced
// into one posted message, so an idle blur costs nothing. A changed
// radius animates on a timer.

/// A blur drawn from snapshots of a native subtree.
final class Win32NativeBlur {
    let lifted: HWND
    /// Logical points of margin, for the largest radius drawn.
    let spread: Double
    var start: Float, target: Float, current: Float
    var duration: Float = 0
    var curve: Animation.Curve = .easeInOut
    var startTime: DWORD = 0
    fileprivate var refreshPosted = false
    /// The last pixels pushed, so an unchanged snapshot isn't pushed again.
    fileprivate var lastPushed: [UInt32] = []
    /// Snapshots taken, for tests.
    fileprivate(set) var snapshots = 0

    init(lifted: HWND, spread: Double, radius: Float, from: Float?, animation: Animation?) {
        self.lifted = lifted
        self.spread = spread
        target = radius
        if let animation, animation.duration > 0, let from, from != radius {
            start = from
            current = from
            duration = Float(animation.duration)
            curve = animation.curve
            startTime = GetTickCount()
        } else {
            start = radius
            current = radius
        }
    }

    var animating: Bool { duration > 0 && current != target }

    /// Snapshots the subtree, blurs it at the current radius and pushes it
    /// to the halo if it changed.
    func refresh() {
        refreshPosted = false
        guard IsWindow(lifted), let halo = win32LiftedLayer(lifted: lifted)?.halo else { return }
        var rect = RECT()
        GetClientRect(lifted, &rect)
        let width = Int(rect.right), height = Int(rect.bottom)
        guard width > 0, height > 0 else { return }
        let margin = Int(px(spread, for: lifted))
        let fullWidth = width + 2 * margin, fullHeight = height + 2 * margin

        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        guard let memory = CreateCompatibleDC(screen) else { return }
        defer { DeleteDC(memory) }
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(fullWidth)
        info.bmiHeader.biHeight = -LONG(fullHeight)  // top-down rows
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let dib = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0),
              let bits else { return }
        defer { DeleteObject(dib) }
        let previous = SelectObject(memory, dib)
        defer { SelectObject(memory, previous) }
        // The subtree draws at the margin; GDI leaves alpha alone, so it is
        // set after: opaque where the subtree is, see-through around it.
        var origin = POINT()
        SetViewportOrgEx(memory, Int32(margin), Int32(margin), &origin)
        SendMessageW(lifted, UINT(WM_PRINT), WPARAM(UInt(bitPattern: Int(bitPattern: memory))),
                     LPARAM(PRF_CLIENT | PRF_CHILDREN | PRF_NONCLIENT | PRF_ERASEBKGND))
        SetViewportOrgEx(memory, origin.x, origin.y, nil)
        GdiFlush()
        snapshots += 1
        let count = fullWidth * fullHeight
        let pixels = UnsafeMutableBufferPointer(start: bits.bindMemory(to: UInt32.self, capacity: count), count: count)
        for y in 0..<fullHeight {
            for x in 0..<fullWidth {
                let inside = x >= margin && x < margin + width && y >= margin && y < margin + height
                pixels[y * fullWidth + x] = inside ? pixels[y * fullWidth + x] | 0xFF00_0000 : 0
            }
        }
        win32GaussianBlur(pixels, width: fullWidth, height: fullHeight, sigma: current * win32BlurDpiScale(lifted))
        let snapshot = Array(pixels)
        guard snapshot != lastPushed else { return }
        lastPushed = snapshot
        win32PushHalo(halo, pixels: snapshot, width: fullWidth, height: fullHeight)
    }

    /// Asks for a refresh on the next message, coalesced.
    func requestRefresh() {
        guard !refreshPosted, IsWindow(lifted) else { return }
        refreshPosted = true
        PostMessageW(lifted, nativeBlurRefreshMessage, 0, 0)
    }

    fileprivate func tick() {
        let raw = min(Float(GetTickCount() &- startTime) / 1000 / duration, 1)
        current = start + (target - start) * applyEasing(raw, curve: curve)
        if raw >= 1 {
            current = target
            KillTimer(lifted, nativeBlurTimerID)
        }
        refresh()
    }
}

/// Pixels per logical point, which turns a radius into a sigma in pixels.
private func win32BlurDpiScale(_ hwnd: HWND) -> Float {
    Float(pxExact(1, for: hwnd))
}

private let nativeBlurRefreshMessage = UINT(WM_APP + 0x4C2)
private let nativeBlurTimerID: UINT_PTR = 9701
private let nativeBlurSubclassID: UINT_PTR = 0x4E424C52  // "NBLR"
private let nativeBlurChildSubclassID: UINT_PTR = 0x4E424C43  // "NBLC"
private var nativeBlurs: [HWND: Win32NativeBlur] = [:]

/// The native blur drawn from `lifted`, if any.
func win32NativeBlur(_ lifted: HWND) -> Win32NativeBlur? { nativeBlurs[lifted] }

/// Blurs the native subtree in `layer`'s lifted window into a halo
/// `spread` past it.
func win32BlurNativeLayer(_ layer: Win32LiftedLayer, radius: Float, spread: Double, from: Float?, animation: Animation?) {
    let lifted = layer.lifted
    let style = win32_GetWindowLongPtrW(lifted, GWL_EXSTYLE)
    win32_SetWindowLongPtrW(lifted, GWL_EXSTYLE, style | LONG_PTR(WS_EX_LAYERED))
    // Alpha 0 would let clicks through; 1 keeps the controls hit-tested.
    SetLayeredWindowAttributes(lifted, 0, 1, DWORD(LWA_ALPHA))
    win32AttachHalo(to: layer, reach: spread) { _, _, _ in [] }  // the blur pushes its pixels
    let blur = Win32NativeBlur(lifted: lifted, spread: spread, radius: radius, from: from, animation: animation)
    nativeBlurs[lifted] = blur
    SetWindowSubclass(lifted, nativeBlurProc, nativeBlurSubclassID, 0)
    watchPaints(below: lifted)
    blur.refresh()
    if blur.animating { SetTimer(lifted, nativeBlurTimerID, 16, nil) }
}

/// Each window in the subtree asks for a new snapshot when it paints.
private func watchPaints(below hwnd: HWND) {
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        SetWindowSubclass(c, nativeBlurChildProc, nativeBlurChildSubclassID, 0)
        watchPaints(below: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

private let nativeBlurChildProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
    switch uMsg {
    case UINT(WM_PAINT), UINT(WM_SETTEXT), UINT(WM_CHAR), UINT(BM_SETSTATE), UINT(BM_SETCHECK), UINT(WM_SIZE):
        var ancestor = GetParent(hwnd)
        while let a = ancestor, nativeBlurs[a] == nil { ancestor = GetParent(a) }
        if let a = ancestor { nativeBlurs[a]?.requestRefresh() }
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, nativeBlurChildProc, uIdSubclass)
    default:
        break
    }
    return result
}

private let nativeBlurProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case nativeBlurRefreshMessage:
        if let hwnd { nativeBlurs[hwnd]?.refresh() }
        return 0
    case UINT(WM_TIMER) where wParam == WPARAM(nativeBlurTimerID):
        if let hwnd { nativeBlurs[hwnd]?.tick() }
        return 0
    case UINT(WM_SIZE):
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        if let hwnd { nativeBlurs[hwnd]?.requestRefresh() }
        return result
    case UINT(WM_NCDESTROY):
        if let hwnd {
            KillTimer(hwnd, nativeBlurTimerID)
            nativeBlurs[hwnd] = nil
        }
        RemoveWindowSubclass(hwnd, nativeBlurProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}
