import WinSDK
import CWin32
import SwiftOpenUI
import Foundation

// MARK: - Effects over native controls
// (docs/proposals/win32-native-control-effects.md, phase 3)
//
// Native controls can't draw blurred, scaled or turned. Their subtree stays
// live in a lifted window that is layered at alpha 1: practically
// invisible, but still hit-tested, so clicks, focus and typing reach the
// real controls. A snapshot of it (WM_PRINT, about 1 ms) is scaled and
// turned about the slot's center, blurred, and pushed to the lifted
// layer's see-through halo. Every window in the subtree asks for a new
// snapshot when it paints or changes; requests are coalesced into one
// posted message, so an idle effect costs nothing. Changed values animate
// on a timer.
//
// Clicks on a scaled or turned drawing: the halo's hit test maps the
// cursor back into the subtree and moves the lifted window so that point
// sits under the cursor, then lets the hit through; the press lands on the
// real control at the right place, so capture, hover and caret placement
// are the control's own. Outside the drawing the subtree lets hits
// through. Nothing moves while a control has the mouse captured.

/// Blur, scale and angle drawn from snapshots of a native subtree.
final class Win32NativeEffect {
    let lifted: HWND
    var start: D2DEffectValues, target: D2DEffectValues, current: D2DEffectValues
    var duration: Float = 0
    var curve: Animation.Curve = .easeInOut
    var startTime: DWORD = 0
    fileprivate var refreshPosted = false
    /// The last pixels pushed, so an unchanged snapshot isn't pushed again.
    fileprivate(set) var lastPushed: [UInt32] = []
    /// Snapshots taken, for tests.
    fileprivate(set) var snapshots = 0

    init(lifted: HWND, target: D2DEffectValues, from: D2DEffectValues?, animation: Animation?) {
        self.lifted = lifted
        self.target = target
        if let animation, animation.duration > 0, let from, from != target {
            start = from
            current = from
            duration = Float(animation.duration)
            curve = animation.curve
            startTime = GetTickCount()
        } else {
            start = target
            current = target
        }
    }

    var animating: Bool { duration > 0 && current != target }
    var transformed: Bool { current.scale != 1 || current.angle != 0 }

    /// Pixels the drawing may reach past the subtree's `width` × `height`
    /// on every side, at any value between `start` and `target`.
    func reach(width: Int, height: Int, pixelsPerPoint: Float) -> Int {
        let w = Float(width), h = Float(height)
        func box(_ v: D2DEffectValues) -> (Float, Float) {
            let a = v.angle * .pi / 180
            let c = abs(cos(a)), s = abs(sin(a))
            return ((w * c + h * s) * v.scale, (w * s + h * c) * v.scale)
        }
        var extent: (Float, Float)
        if start.angle != target.angle {
            // Turning through every angle between: room for the diagonal.
            let d = (w * w + h * h).squareRoot() * max(start.scale, target.scale)
            extent = (d, d)
        } else {
            let a = box(start), b = box(target)
            extent = (max(a.0, b.0), max(a.1, b.1))
        }
        let transform = max(0, (extent.0 - w) / 2, (extent.1 - h) / 2)
        let blur = 3 * max(start.blur, target.blur) * pixelsPerPoint
        return Int((transform + blur).rounded(.up))
    }

    /// Snapshots the subtree, draws it with the current values and pushes
    /// it to the halo if it changed.
    func refresh() {
        refreshPosted = false
        guard IsWindow(lifted), let layer = win32LiftedLayer(lifted: lifted), let halo = layer.halo else { return }
        var rect = RECT()
        GetClientRect(lifted, &rect)
        let width = Int(rect.right), height = Int(rect.bottom)
        guard width > 0, height > 0 else { return }
        let scale = Float(pxExact(1, for: lifted))
        // A layer lifted into this one draws past it in its halo (an inner
        // scale's overflow, #665): the snapshot takes that in too.
        let (inner, opaque) = innerReach()
        let sourceWidth = width + 2 * inner, sourceHeight = height + 2 * inner
        // The halo grows to what the drawing needs; its margin is whole points.
        let reachPixels = reach(width: sourceWidth, height: sourceHeight, pixelsPerPoint: scale) + inner
        let needed = Double(Float(reachPixels) / scale).rounded(.up)
        if needed != halo.reach {
            halo.reach = needed
            win32SyncLiftedLayer(layer, raise: false)
        }
        let margin = Int(px(halo.reach, for: lifted))
        guard let source = snapshot(width: width, height: height, inner: inner, opaque: opaque) else { return }
        snapshots += 1
        let fullWidth = width + 2 * margin, fullHeight = height + 2 * margin
        var pixels = [UInt32](repeating: 0, count: fullWidth * fullHeight)
        if !transformed {
            let at = margin - inner
            for y in 0..<sourceHeight {
                for x in 0..<sourceWidth { pixels[(y + at) * fullWidth + x + at] = source[y * sourceWidth + x] }
            }
        } else {
            draw(source, width: sourceWidth, height: sourceHeight, into: &pixels, fullWidth: fullWidth, fullHeight: fullHeight)
        }
        pixels.withUnsafeMutableBufferPointer {
            win32GaussianBlur($0, width: fullWidth, height: fullHeight, sigma: current.blur * scale)
        }
        if current.opacity < 1 {
            // Premultiplied: every channel scales with the alpha.
            let o = max(0, current.opacity)
            for i in pixels.indices where pixels[i] != 0 {
                let p = pixels[i]
                func c(_ shift: UInt32) -> UInt32 { UInt32((Float((p >> shift) & 0xFF) * o).rounded()) << shift }
                pixels[i] = c(0) | c(8) | c(16) | c(24)
            }
        }
        guard pixels != lastPushed else { return }
        lastPushed = pixels
        win32PushHalo(halo, pixels: pixels, width: fullWidth, height: fullHeight)
    }

    /// Pixels the layers lifted into this one reach past it (their halos,
    /// and lifted windows that print themselves, as an `.offset`'s), and
    /// the latter's rectangles in screen pixels: opaque in the snapshot.
    /// Each counts as `printTree` draws it: clipped to every window between
    /// it and this one (a scroll view's content reaches far past its
    /// viewport), and not at all when hidden or inside a layer that draws
    /// only in its halo (#665).
    private func innerReach() -> (reach: Int, opaque: [RECT]) {
        var own = RECT()
        GetWindowRect(lifted, &own)
        var reach: LONG = 0
        var opaque: [RECT] = []
        func visit(_ hwnd: HWND, clip: RECT?) {
            var child = GetWindow(hwnd, UINT(GW_CHILD))
            while let c = child {
                child = GetWindow(c, UINT(GW_HWNDNEXT))
                guard win32_GetWindowLongPtrW(c, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0 else { continue }
                var r = RECT()
                GetWindowRect(c, &r)
                if let clip {
                    var clipped = RECT()
                    guard IntersectRect(&clipped, &r, [clip]) else { continue }
                    r = clipped
                }
                let haloOnly = win32DrawsOnlyInHalo(c)
                let isHalo = win32IsLiftHalo(c)
                let printsItself = win32LiftedLayer(lifted: c) != nil && !haloOnly
                if isHalo || printsItself {
                    reach = max(reach, own.left - r.left, own.top - r.top, r.right - own.right, r.bottom - own.bottom)
                    if printsItself { opaque.append(r) }
                }
                if !haloOnly { visit(c, clip: r) }
            }
        }
        visit(lifted, clip: nil)
        return (Int(reach), opaque)
    }

    /// The subtree's pixels, top-down: `width` × `height`, opaque, with
    /// `inner` pixels around them on every side where only the halos of
    /// layers inside draw (see-through where they don't).
    private func snapshot(width: Int, height: Int, inner: Int = 0, opaque: [RECT] = []) -> [UInt32]? {
        let fullWidth = width + 2 * inner, fullHeight = height + 2 * inner
        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        guard let memory = CreateCompatibleDC(screen) else { return nil }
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
              let bits else { return nil }
        defer { DeleteObject(dib) }
        bits.initializeMemory(as: UInt32.self, repeating: 0, count: fullWidth * fullHeight)
        let previous = SelectObject(memory, dib)
        defer { SelectObject(memory, previous) }
        let outerTarget = win32SnapshotTarget
        win32SnapshotTarget = lifted
        defer { win32SnapshotTarget = outerTarget }
        printTree(lifted, into: memory, at: POINT(x: LONG(inner), y: LONG(inner)))
        GdiFlush()
        // GDI leaves alpha alone: the subtree is opaque, and so are lifted
        // windows inside that print themselves. Elsewhere around it only
        // halos drew, blended with their own alpha; what has none is
        // see-through (GDI may have drawn there with alpha 0).
        var own = RECT()
        GetWindowRect(lifted, &own)
        var solid = [RECT(left: LONG(inner), top: LONG(inner), right: LONG(inner + width), bottom: LONG(inner + height))]
        for r in opaque {
            let dx = LONG(inner) - own.left, dy = LONG(inner) - own.top
            solid.append(RECT(left: r.left + dx, top: r.top + dy, right: r.right + dx, bottom: r.bottom + dy))
        }
        let pixels = bits.bindMemory(to: UInt32.self, capacity: fullWidth * fullHeight)
        var result = [UInt32](repeating: 0, count: fullWidth * fullHeight)
        for y in 0..<fullHeight {
            for x in 0..<fullWidth {
                let p = pixels[y * fullWidth + x]
                let inSolid = solid.contains { LONG(x) >= $0.left && LONG(x) < $0.right && LONG(y) >= $0.top && LONG(y) < $0.bottom }
                result[y * fullWidth + x] = inSolid ? p | 0xFF00_0000 : (p >> 24 == 0 ? 0 : p)
            }
        }
        return result
    }

    /// Prints `hwnd` at `origin`, then its shown children from the bottom
    /// of the z-order up, each clipped to its rectangle: a layer lifted
    /// into this one and its halo are children that overlap the others, so
    /// the order matters (WM_PRINT's own PRF_CHILDREN prints the top one
    /// first). A layer that draws only in its halo is left out: its halo
    /// prints what it shows (#665).
    private func printTree(_ hwnd: HWND, into hdc: HDC, at origin: POINT) {
        let saved = SaveDC(hdc)
        defer { RestoreDC(hdc, saved) }
        var previousOrigin = POINT()
        SetViewportOrgEx(hdc, origin.x, origin.y, &previousOrigin)
        SendMessageW(hwnd, UINT(WM_PRINT), WPARAM(UInt(bitPattern: Int(bitPattern: hdc))),
                     LPARAM(PRF_CLIENT | PRF_NONCLIENT | PRF_ERASEBKGND))
        var parentRect = RECT()
        GetWindowRect(hwnd, &parentRect)
        var child = GetWindow(hwnd, UINT(GW_CHILD)).flatMap { GetWindow($0, UINT(GW_HWNDLAST)) }
        while let c = child {
            child = GetWindow(c, UINT(GW_HWNDPREV))
            guard win32_GetWindowLongPtrW(c, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0,
                  !win32DrawsOnlyInHalo(c) else { continue }
            var r = RECT()
            GetWindowRect(c, &r)
            let at = POINT(x: origin.x + r.left - parentRect.left, y: origin.y + r.top - parentRect.top)
            let inner = SaveDC(hdc)
            SetViewportOrgEx(hdc, 0, 0, nil)
            IntersectClipRect(hdc, at.x, at.y, at.x + r.right - r.left, at.y + r.bottom - r.top)
            // A window region (.clipShape, .cornerRadius, .clipped) clips
            // what it and everything in it print, as on screen: WM_PRINT
            // doesn't apply it (#680).
            if let region = CreateRectRgn(0, 0, 0, 0) {
                if GetWindowRgn(c, region) != ERROR {
                    OffsetRgn(region, at.x, at.y)
                    ExtSelectClipRgn(hdc, region, RGN_AND)
                }
                DeleteObject(region)
            }
            printTree(c, into: hdc, at: at)
            RestoreDC(hdc, inner)
        }
    }

    /// Draws `source`, scaled and turned about the center, into the middle
    /// of `pixels`, sampling bilinearly (premultiplied, so edges fade).
    private func draw(_ source: [UInt32], width: Int, height: Int,
                      into pixels: inout [UInt32], fullWidth: Int, fullHeight: Int) {
        let a = current.angle * .pi / 180, s = current.scale
        guard s > 0 else { return }
        let cosA = cos(a), sinA = sin(a)
        let cx = Float(fullWidth) / 2, cy = Float(fullHeight) / 2
        let hw = Float(width) / 2, hh = Float(height) / 2
        func texel(_ x: Int, _ y: Int) -> SIMD4<Float> {
            guard x >= 0, x < width, y >= 0, y < height else { return .zero }
            let p = source[y * width + x]
            return SIMD4(Float(p & 0xFF), Float((p >> 8) & 0xFF), Float((p >> 16) & 0xFF), Float(p >> 24))
        }
        for y in 0..<fullHeight {
            for x in 0..<fullWidth {
                // Inverse: undo the turn, then the scale (pixel centers).
                let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy
                let u = (cosA * dx + sinA * dy) / s + hw - 0.5
                let v = (-sinA * dx + cosA * dy) / s + hh - 0.5
                guard u > -1, v > -1, u < Float(width), v < Float(height) else { continue }
                let x0 = Int(u.rounded(.down)), y0 = Int(v.rounded(.down))
                let fx = u - Float(x0), fy = v - Float(y0)
                let top = texel(x0, y0) * (1 - fx) + texel(x0 + 1, y0) * fx
                let bottom = texel(x0, y0 + 1) * (1 - fx) + texel(x0 + 1, y0 + 1) * fx
                let c = top * (1 - fy) + bottom * fy
                pixels[y * fullWidth + x] = UInt32(c.x.rounded()) | UInt32(c.y.rounded()) << 8
                    | UInt32(c.z.rounded()) << 16 | UInt32(c.w.rounded()) << 24
            }
        }
    }

    /// The point in the subtree (client pixels) drawn at `screen`, or nil
    /// if nothing of it is drawn there.
    func subtreePoint(atScreen screen: POINT) -> POINT? {
        guard let layer = win32LiftedLayer(lifted: lifted) else { return nil }
        var slot = RECT(), client = RECT()
        GetWindowRect(layer.placeholder, &slot)
        GetClientRect(lifted, &client)
        let a = current.angle * .pi / 180, s = current.scale
        guard s > 0 else { return nil }
        let dx = Float(screen.x) + 0.5 - Float(slot.left + slot.right) / 2
        let dy = Float(screen.y) + 0.5 - Float(slot.top + slot.bottom) / 2
        let u = (cos(a) * dx + sin(a) * dy) / s + Float(client.right) / 2
        let v = (-sin(a) * dx + cos(a) * dy) / s + Float(client.bottom) / 2
        guard u >= 0, v >= 0, u < Float(client.right), v < Float(client.bottom) else { return nil }
        return POINT(x: Int32(u.rounded(.down)), y: Int32(v.rounded(.down)))
    }

    /// Moves the lifted window so the subtree point drawn at `screen` is
    /// under it. Returns false if nothing is drawn there.
    @discardableResult
    func moveUnder(screen: POINT) -> Bool {
        guard let local = subtreePoint(atScreen: screen), let parent = GetParent(lifted) else { return false }
        var origin = POINT(x: screen.x - local.x, y: screen.y - local.y)
        ScreenToClient(parent, &origin)
        var r = RECT()
        GetWindowRect(lifted, &r)
        var current = POINT(x: r.left, y: r.top)
        ScreenToClient(parent, &current)
        if current.x != origin.x || current.y != origin.y {
            SetWindowPos(lifted, nil, origin.x, origin.y, 0, 0,
                         UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
        }
        return true
    }

    /// Asks for a refresh on the next message, coalesced.
    func requestRefresh() {
        guard !refreshPosted, IsWindow(lifted) else { return }
        refreshPosted = true
        PostMessageW(lifted, nativeEffectRefreshMessage, 0, 0)
    }

    fileprivate func tick() {
        let raw = min(Float(GetTickCount() &- startTime) / 1000 / duration, 1)
        current = start.interpolated(to: target, applyEasing(raw, curve: curve))
        if raw >= 1 {
            current = target
            KillTimer(lifted, nativeEffectTimerID)
        }
        refresh()
    }
}

private let nativeEffectRefreshMessage = UINT(WM_APP + 0x4C2)
private let nativeEffectTimerID: UINT_PTR = 9701
private let nativeEffectSubclassID: UINT_PTR = 0x4E424C52  // "NBLR"
private let nativeEffectChildSubclassID: UINT_PTR = 0x4E424C43  // "NBLC"
private var nativeEffects: [HWND: Win32NativeEffect] = [:]
/// Halo → lifted window, for the halo's hit test.
private var nativeEffectHalos: [HWND: HWND] = [:]

/// The native effect drawn from `lifted`, if any.
func win32NativeEffect(_ lifted: HWND) -> Win32NativeEffect? { nativeEffects[lifted] }

/// The lifted window whose snapshot is being taken.
nonisolated(unsafe) var win32SnapshotTarget: HWND?

/// A lifted window whose content is drawn only through its halo: a native
/// effect's (nearly invisible), or one with an empty region (a blurred,
/// scaled or turned surface).
func win32DrawsOnlyInHalo(_ lifted: HWND) -> Bool {
    guard let layer = win32LiftedLayer(lifted: lifted), layer.halo != nil else { return false }
    if nativeEffects[lifted] != nil { return true }
    guard let region = CreateRectRgn(0, 0, 0, 0) else { return false }
    defer { DeleteObject(region) }
    return GetWindowRgn(lifted, region) == NULLREGION
}

/// Something under `hwnd` drew anew: the effect around it, if any, takes a
/// new snapshot.
func win32SubtreeChanged(_ hwnd: HWND) {
    owningEffect(hwnd)?.requestRefresh()
}

/// Draws the native subtree in `layer`'s lifted window with `target`
/// (blur, scale, angle) into a halo around it.
func win32ApplyNativeEffect(_ layer: Win32LiftedLayer, target: D2DEffectValues, from: D2DEffectValues?,
                            animation: Animation?) {
    let lifted = layer.lifted
    let style = win32_GetWindowLongPtrW(lifted, GWL_EXSTYLE)
    win32_SetWindowLongPtrW(lifted, GWL_EXSTYLE, style | LONG_PTR(WS_EX_LAYERED))
    // Alpha 0 would let clicks through; 1 keeps the controls hit-tested.
    SetLayeredWindowAttributes(lifted, 0, 1, DWORD(LWA_ALPHA))
    win32AttachHalo(to: layer, reach: 0) { _, _, _ in [] }  // the effect pushes its pixels
    let effect = Win32NativeEffect(lifted: lifted, target: target, from: from, animation: animation)
    nativeEffects[lifted] = effect
    if let halo = layer.halo?.hwnd { nativeEffectHalos[halo] = lifted }
    SetWindowSubclass(lifted, nativeEffectProc, nativeEffectSubclassID, 0)
    watchSubtree(below: lifted)
    effect.refresh()
    if effect.animating { SetTimer(lifted, nativeEffectTimerID, 16, nil) }
}

/// The halo of a transformed native subtree was hit: move the subtree so
/// the press lands on what is drawn there.
func win32NativeEffectHaloHitTest(_ halo: HWND, lParam: LPARAM) {
    guard GetCapture() == nil, let lifted = nativeEffectHalos[halo],
          let effect = nativeEffects[lifted], effect.transformed else { return }
    effect.moveUnder(screen: screenPoint(lParam))
}

private func screenPoint(_ lParam: LPARAM) -> POINT {
    POINT(x: Int32(Int16(truncatingIfNeeded: lParam & 0xFFFF)),
          y: Int32(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF)))
}

/// The effect whose subtree holds `hwnd`.
private func owningEffect(_ hwnd: HWND) -> Win32NativeEffect? {
    var node: HWND? = hwnd
    while let n = node {
        if let effect = nativeEffects[n] { return effect }
        node = GetParent(n)
    }
    return nil
}

/// The effect that draws `hwnd`'s pixels from its snapshots: none if a
/// layer in between draws only in its halo (a blurred or turned surface),
/// whose pushes ask for a new snapshot themselves, only when they change.
/// Its window repaints whenever it's printed; asking on that would loop.
private func effectDrawing(_ hwnd: HWND) -> Win32NativeEffect? {
    var node: HWND? = hwnd
    while let n = node {
        if let effect = nativeEffects[n] { return effect }
        if win32LiftedLayer(lifted: n) != nil, win32DrawsOnlyInHalo(n) { return nil }
        node = GetParent(n)
    }
    return nil
}

/// Each window in the subtree asks for a new snapshot when it paints or
/// changes, and lets hits through where it isn't drawn.
private func watchSubtree(below hwnd: HWND) {
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        SetWindowSubclass(c, nativeEffectChildProc, nativeEffectChildSubclassID, 0)
        watchSubtree(below: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

/// Outside a transformed drawing, hits go through to what is beneath.
/// Inside nested effects, nothing is drawn where any of them draws nothing
/// (an outer scale below 1 around a blurred control, #665).
private func passesHitThrough(_ hwnd: HWND, lParam: LPARAM) -> Bool {
    guard GetCapture() == nil else { return false }
    let screen = screenPoint(lParam)
    var node: HWND? = hwnd
    while let n = node {
        if let effect = nativeEffects[n], effect.transformed, effect.subtreePoint(atScreen: screen) == nil {
            return true
        }
        node = GetParent(n)
    }
    return false
}

private let nativeEffectChildProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    if uMsg == UINT(WM_NCHITTEST), let hwnd, passesHitThrough(hwnd, lParam: lParam) {
        return LRESULT(HTTRANSPARENT)
    }
    let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
    switch uMsg {
    case UINT(WM_PAINT), UINT(WM_SETTEXT), UINT(WM_CHAR), UINT(BM_SETSTATE), UINT(BM_SETCHECK), UINT(WM_SIZE):
        if let hwnd, let parent = GetParent(hwnd) { effectDrawing(parent)?.requestRefresh() }
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, nativeEffectChildProc, uIdSubclass)
    default:
        break
    }
    return result
}

private let nativeEffectProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case nativeEffectRefreshMessage:
        if let hwnd { nativeEffects[hwnd]?.refresh() }
        return 0
    case UINT(WM_TIMER) where wParam == WPARAM(nativeEffectTimerID):
        if let hwnd { nativeEffects[hwnd]?.tick() }
        return 0
    case UINT(WM_NCHITTEST):
        if let hwnd, passesHitThrough(hwnd, lParam: lParam) { return LRESULT(HTTRANSPARENT) }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_SIZE):
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        if let hwnd { nativeEffects[hwnd]?.requestRefresh() }
        return result
    case UINT(WM_NCDESTROY):
        if let hwnd {
            KillTimer(hwnd, nativeEffectTimerID)
            nativeEffects[hwnd] = nil
            nativeEffectHalos = nativeEffectHalos.filter { $0.value != hwnd }
        }
        RemoveWindowSubclass(hwnd, nativeEffectProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}
