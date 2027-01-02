import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - Lifted layers (docs/proposals/win32-visual-overflow.md)
//
// A modifier that draws outside its layout slot (`.offset`, a blur's
// spread, a shadow) keeps a *placeholder* of its layout size in the slot,
// and renders its content into a *lifted* window parented to the nearest
// *lift root*: an ancestor that bounds drawing anyway. The lifted window is
// placed over the placeholder, moved by `dx`/`dy` and enlarged by `outset`
// on every side.
//
// Layout only ever sees the placeholder. Every ancestor between the
// placeholder and the root is subclassed so that when it moves, resizes,
// shows or hides, the lifted windows beneath it follow.

/// Where a lifted window goes relative to its placeholder, in logical
/// points.
struct Win32LiftGeometry: Equatable {
    var dx: Double = 0
    var dy: Double = 0
    /// Extra room on every side, e.g. for a blur's spread.
    var outset: Double = 0
    /// The content fills the whole lifted window (it draws its own outset,
    /// as a blur does), rather than sitting over the slot inside it.
    var contentFillsLifted = false
    /// The outset is a halo (a shadow's) that the views beneath show
    /// through: the lifted window's region leaves out their windows there,
    /// as a child window can't be see-through.
    var outsetYieldsToNeighbors = false
    /// Lifted layers inside the content are lifted into this one, not
    /// past it: an effect drawn from snapshots of the lifted window (a
    /// native effect) then sees what they draw (#665).
    var holdsNestedLayers = false
}

/// Lifted windows that are lift roots for the layers inside them.
private var nestingLiftedWindows: Set<HWND> = []

final class Win32LiftedLayer {
    let placeholder: HWND
    let lifted: HWND
    /// The content, inside `lifted`.
    var content: HWND?
    var geometry: Win32LiftGeometry
    /// A running move from one offset to `geometry`'s.
    fileprivate var animation: LiftAnimation?
    /// A region update is posted and not yet done.
    fileprivate var regionPending = false
    /// A see-through window just below `lifted` (a shadow's halo).
    var halo: Win32LiftHalo?

    init(placeholder: HWND, lifted: HWND, geometry: Win32LiftGeometry) {
        self.placeholder = placeholder
        self.lifted = lifted
        self.geometry = geometry
    }
}

fileprivate struct LiftAnimation {
    let from: (dx: Double, dy: Double)
    let to: (dx: Double, dy: Double)
    let start: DWORD
    let duration: Float
    let curve: Animation.Curve
}

private let liftAnimationTimerID: UINT_PTR = 9600

/// Moves `layer`'s lifted window from offset (`dx`, `dy`) to its geometry's
/// over `animation` (an `.offset` that changed under an animation). The
/// placeholder doesn't move: layout is unchanged.
func win32AnimateLiftedLayer(_ layer: Win32LiftedLayer, fromDx dx: Double, dy: Double, animation: Animation) {
    let to = (dx: layer.geometry.dx, dy: layer.geometry.dy)
    guard animation.duration > 0, dx != to.dx || dy != to.dy else { return }
    layer.animation = LiftAnimation(from: (dx, dy), to: to, start: GetTickCount(),
                                    duration: Float(animation.duration), curve: animation.curve)
    layer.geometry.dx = dx
    layer.geometry.dy = dy
    win32SyncLiftedLayer(layer, raise: false)
    SetTimer(layer.lifted, liftAnimationTimerID, 16, nil)
}

/// One frame of a running move; ends it at the target.
private func tickLiftAnimation(_ layer: Win32LiftedLayer) {
    guard let animation = layer.animation else {
        KillTimer(layer.lifted, liftAnimationTimerID)
        return
    }
    let raw = min(Float(GetTickCount() &- animation.start) / 1000 / animation.duration, 1)
    let t = Double(applyEasing(raw, curve: animation.curve))
    layer.geometry.dx = animation.from.dx + (animation.to.dx - animation.from.dx) * t
    layer.geometry.dy = animation.from.dy + (animation.to.dy - animation.from.dy) * t
    if raw >= 1 {
        layer.geometry.dx = animation.to.dx
        layer.geometry.dy = animation.to.dy
        layer.animation = nil
        KillTimer(layer.lifted, liftAnimationTimerID)
    }
    win32SyncLiftedLayer(layer, raise: false)
    // Paint what the move uncovered now: until its own WM_PAINT comes
    // round, the strip the content left keeps its old pixels.
    if let root = GetParent(layer.lifted) {
        RedrawWindow(root, nil, nil, UINT(RDW_UPDATENOW | RDW_ALLCHILDREN))
    }
}

/// A window being shown or hidden (WM_SHOWWINDOW), before its style says so.
private var pendingVisibility: [HWND: Bool] = [:]

/// Live layers by placeholder. UI thread only.
private var liftedLayers: [HWND: Win32LiftedLayer] = [:]
/// The same layers by their lifted window, and by their halo.
private var layersByLifted: [HWND: Win32LiftedLayer] = [:]
private var layersByHalo: [HWND: Win32LiftedLayer] = [:]

/// The layer whose placeholder is `hwnd`.
func win32LiftedLayer(placeholder hwnd: HWND) -> Win32LiftedLayer? { liftedLayers[hwnd] }

/// The layer whose lifted window is `hwnd`.
func win32LiftedLayer(lifted hwnd: HWND) -> Win32LiftedLayer? { layersByLifted[hwnd] }

/// Creates a placeholder in `context.parent` and renders `render`'s content
/// into a lifted window. Returns the placeholder, sized to the content: it
/// is what layout places.
func win32CreateLiftedLayer(in context: RenderContext, geometry: Win32LiftGeometry,
                            render: (RenderContext) -> HWND?) -> HWND? {
    registerLiftClassesIfNeeded(hInstance: context.hInstance)
    guard let placeholder = CreateWindowExW(
        0, liftPlaceholderClassName, nil, DWORD(WS_CHILD | WS_VISIBLE),
        0, 0, 0, 0, context.parent, nil, context.hInstance, nil
    ) else { return nil }
    // It only holds the content's place: an empty region, so it doesn't
    // paint over, or clip, what is beneath it (the track a handle sits on).
    SetWindowRgn(placeholder, CreateRectRgn(0, 0, 0, 0), false)
    // Hidden until the first sync places it.
    guard let lifted = CreateWindowExW(
        0, liftedClassName, nil, DWORD(WS_CHILD | WS_CLIPCHILDREN),
        0, 0, 0, 0, placeholder, nil, context.hInstance, nil
    ) else { return placeholder }

    let layer = Win32LiftedLayer(placeholder: placeholder, lifted: lifted, geometry: geometry)
    liftedLayers[placeholder] = layer
    layersByLifted[lifted] = layer
    if geometry.holdsNestedLayers { nestingLiftedWindows.insert(lifted) }

    if let content = render(RenderContext(parent: lifted, hInstance: context.hInstance)) {
        layer.content = content
        var r = RECT()
        GetWindowRect(content, &r)
        SetWindowPos(placeholder, nil, 0, 0, r.right - r.left, r.bottom - r.top,
                     UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
    }
    win32SyncLiftedLayer(layer)
    return placeholder
}

/// The ancestor a lifted window is parented to: the nearest view host
/// container, scroll view content, window with a clip region, or the
/// top-level window.
func win32LiftRoot(for placeholder: HWND) -> HWND {
    var current = placeholder
    while let parent = GetParent(current) {
        if isLiftRoot(parent) { return parent }
        current = parent
    }
    return current
}

private func isLiftRoot(_ hwnd: HWND) -> Bool {
    // A top-level window (no WS_CHILD) ends the chain.
    if win32_GetWindowLongPtrW(hwnd, GWL_STYLE) & LONG_PTR(WS_CHILD) == 0 { return true }
    if nestingLiftedWindows.contains(hwnd) { return true }
    let name = className(of: hwnd)
    if name == "SwiftUIContainer" { return true }
    if let parent = GetParent(hwnd), className(of: parent) == "SwiftUIScrollView" { return true }
    // A clip region (.clipped(), .clipShape()) bounds what's drawn inside.
    if let region = CreateRectRgn(0, 0, 0, 0) {
        defer { DeleteObject(region) }
        if GetWindowRgn(hwnd, region) != ERROR { return true }
    }
    return false
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

/// Places `layer`'s lifted window over its placeholder, in its lift root,
/// shown when the placeholder is, and hooks the ancestors in between.
///
/// With `raise`, the lifted window also goes to the top of the root's
/// children. A move from an animation keeps its place: a layer lifted from
/// inside this one is above it, and raising this one over it, even until
/// the move's own hook raises it back, can show a frame without it.
func win32SyncLiftedLayer(_ layer: Win32LiftedLayer, raise: Bool = true) {
    guard IsWindow(layer.placeholder), IsWindow(layer.lifted) else { return }
    if win32DefersLiftSync(under: layer.placeholder) { return }
    let root = win32LiftRoot(for: layer.placeholder)
    if GetParent(layer.lifted) != root {
        SetParent(layer.lifted, root)
        invalidateInheritedBackgrounds()
    }

    var rect = RECT()
    GetWindowRect(layer.placeholder, &rect)
    var origin = POINT(x: rect.left, y: rect.top)
    ScreenToClient(root, &origin)
    let width = rect.right - rect.left, height = rect.bottom - rect.top
    let dx = px(layer.geometry.dx, for: root), dy = px(layer.geometry.dy, for: root)
    let outset = px(layer.geometry.outset, for: root)

    // Shown when the placeholder and its ancestors below the root are; the
    // root hides the lifted window with itself.
    var visible = true
    var node: HWND? = layer.placeholder
    while let n = node, n != root {
        let shown = pendingVisibility[n]
            ?? (win32_GetWindowLongPtrW(n, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0)
        if !shown { visible = false; break }
        node = GetParent(n)
    }
    SetWindowPos(layer.lifted, nil,  // nil == HWND_TOP
                 origin.x + dx - outset, origin.y + dy - outset,
                 width + 2 * outset, height + 2 * outset,
                 UINT(SWP_NOACTIVATE) | UINT(raise ? 0 : SWP_NOZORDER)
                    | UINT(visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW))
    if let content = layer.content {
        if layer.geometry.contentFillsLifted {
            SetWindowPos(content, nil, 0, 0, width + 2 * outset, height + 2 * outset,
                         UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        } else {
            SetWindowPos(content, nil, outset, outset, width, height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        }
    }
    if let halo = layer.halo {
        win32SyncHalo(halo, layer: layer, root: root, origin: POINT(x: origin.x + dx - outset, y: origin.y + dy - outset),
                      size: SIZE(cx: width + 2 * outset, cy: height + 2 * outset), visible: visible)
    }
    clipSiblingsBelow(layer.lifted)
    if layer.geometry.outsetYieldsToNeighbors, !layer.regionPending {
        // After the layout running now has placed the neighbors.
        layer.regionPending = true
        PostMessageW(layer.lifted, liftRegionMessage, 0, 0)
    }

    // Follow every ancestor below the root; the root moving moves the
    // lifted window with it.
    var ancestor = GetParent(layer.placeholder)
    while let a = ancestor, a != root {
        SetWindowSubclass(a, liftAncestorProc, liftAncestorSubclassID, 0)
        ancestor = GetParent(a)
    }
}

private let liftRegionMessage = UINT(WM_APP + 0x4C1)

/// Sets the lifted window's region to its slot plus the parts of its outset
/// that no view beneath it covers: those views' windows (the leaves under
/// the lift root, outside lifted layers) show through the halo.
func win32UpdateLiftedRegion(_ layer: Win32LiftedLayer) {
    layer.regionPending = false
    guard IsWindow(layer.lifted) else { return }
    let root = win32LiftRoot(for: layer.placeholder)
    var bounds = RECT()
    GetWindowRect(layer.lifted, &bounds)
    let width = bounds.right - bounds.left, height = bounds.bottom - bounds.top
    guard width > 0, height > 0, let region = CreateRectRgn(0, 0, width, height) else { return }

    func subtractLeaves(under hwnd: HWND) {
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            defer { child = GetWindow(c, UINT(GW_HWNDNEXT)) }
            guard c != layer.placeholder, className(of: c) != "SwiftUILifted",
                  win32_GetWindowLongPtrW(c, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0 else { continue }
            if GetWindow(c, UINT(GW_CHILD)) != nil {
                subtractLeaves(under: c)
                continue
            }
            var r = RECT()
            GetWindowRect(c, &r)
            guard r.right > bounds.left, r.left < bounds.right, r.bottom > bounds.top, r.top < bounds.bottom,
                  let leaf = CreateRectRgn(r.left - bounds.left, r.top - bounds.top,
                                           r.right - bounds.left, r.bottom - bounds.top) else { continue }
            CombineRgn(region, region, leaf, RGN_DIFF)
            DeleteObject(leaf)
        }
    }
    subtractLeaves(under: root)

    // The slot itself always draws: the content is there.
    let outset = px(layer.geometry.outset, for: layer.lifted)
    if let slot = CreateRectRgn(outset, outset, width - outset, height - outset) {
        CombineRgn(region, region, slot, RGN_OR)
        DeleteObject(slot)
    }
    SetWindowRgn(layer.lifted, region, true)  // the system owns the region now
}

/// Whether a WM_NCHITTEST point (screen coordinates in `lParam`) is over
/// the layer's slot, moved by its offset: outside it is the outset.
func win32PointIsOverSlot(_ layer: Win32LiftedLayer, lParam: LPARAM) -> Bool {
    let x = Int32(Int16(truncatingIfNeeded: lParam & 0xFFFF))
    let y = Int32(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF))
    var rect = RECT()
    GetWindowRect(layer.lifted, &rect)
    let outset = px(layer.geometry.outset, for: layer.lifted)
    return x >= rect.left + outset && x < rect.right - outset
        && y >= rect.top + outset && y < rect.bottom - outset
}

/// Windows paint over a sibling above them unless they have
/// WS_CLIPSIBLINGS: give it to the root's other children, so the content
/// they hold doesn't paint over the lifted window.
private func clipSiblingsBelow(_ lifted: HWND) {
    var sibling = GetWindow(lifted, UINT(GW_HWNDNEXT))
    while let s = sibling {
        let style = win32_GetWindowLongPtrW(s, GWL_STYLE)
        if style & LONG_PTR(WS_CLIPSIBLINGS) == 0 {
            win32_SetWindowLongPtrW(s, GWL_STYLE, style | LONG_PTR(WS_CLIPSIBLINGS))
        }
        sibling = GetWindow(s, UINT(GW_HWNDNEXT))
    }
}

/// Syncs every layer whose placeholder is `hwnd` or below it.
func win32SyncLiftedLayers(under hwnd: HWND) {
    guard !liftedLayers.isEmpty else { return }
    if win32DefersLiftSync(under: hwnd) { return }
    for layer in Array(liftedLayers.values)
    where layer.placeholder == hwnd || IsChild(hwnd, layer.placeholder) {
        win32SyncLiftedLayer(layer)
    }
}

/// Syncs, outer layers first, every layer whose placeholder is one of
/// `movers` or below one: the windows that moved while layout was held.
func win32SyncLiftedLayers(underAnyOf movers: Set<HWND>) {
    guard !liftedLayers.isEmpty, !movers.isEmpty else { return }
    var due: [(layer: Win32LiftedLayer, depth: Int)] = []
    for layer in liftedLayers.values {
        var depth = 0
        var moved = false
        var node: HWND? = layer.placeholder
        while let n = node {
            if movers.contains(n) { moved = true }
            depth += 1
            node = GetParent(n)
        }
        if moved { due.append((layer, depth)) }
    }
    for entry in due.sorted(by: { $0.depth < $1.depth }) {
        win32SyncLiftedLayer(entry.layer)
    }
}

private let liftAncestorSubclassID: UINT_PTR = 0x4C494654  // "LIFT"

private let liftAncestorProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case UINT(WM_WINDOWPOSCHANGED):
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        if let hwnd { win32SyncLiftedLayers(under: hwnd) }
        return result
    case UINT(WM_SHOWWINDOW):
        // Sent before the style changes, and (while the top-level window
        // isn't on screen) without a WM_WINDOWPOSCHANGED: sync with the
        // new state given here.
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        if let hwnd {
            pendingVisibility[hwnd] = wParam != 0
            win32SyncLiftedLayers(under: hwnd)
            pendingVisibility[hwnd] = nil
        }
        return result
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, liftAncestorProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Window classes

private let liftPlaceholderClassName: UnsafePointer<WCHAR> = wideLiteral("SwiftUILiftPlaceholder")
private let liftedClassName: UnsafePointer<WCHAR> = wideLiteral("SwiftUILifted")

private func wideLiteral(_ string: String) -> UnsafePointer<WCHAR> {
    string.withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}

private var liftClassesRegistered = false

private func registerLiftClassesIfNeeded(hInstance: HINSTANCE) {
    guard !liftClassesRegistered else { return }
    liftClassesRegistered = true
    for (name, proc) in [(liftPlaceholderClassName, liftPlaceholderWndProc),
                         (liftedClassName, liftedWndProc)] {
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = proc
        wc.hInstance = hInstance
        wc.lpszClassName = name
        RegisterClassExW(&wc)
    }
}

/// The placeholder: empty, painted as the background behind it. Its own
/// moves and size changes move the lifted window; destroying it destroys
/// the lifted window.
private let liftPlaceholderWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)
    case UINT(WM_WINDOWPOSCHANGED):
        if let hwnd, let layer = liftedLayers[hwnd] { win32SyncLiftedLayer(layer) }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    case UINT(WM_NCDESTROY):
        if let hwnd, let layer = liftedLayers.removeValue(forKey: hwnd) {
            nestingLiftedWindows.remove(layer.lifted)
            layersByLifted[layer.lifted] = nil
            if let halo = layer.halo?.hwnd { layersByHalo[halo] = nil }
            if IsWindow(layer.lifted) { DestroyWindow(layer.lifted) }
            if let halo = layer.halo?.hwnd, IsWindow(halo) { DestroyWindow(halo) }
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

/// The lifted window: forwards control colors and commands to the
/// placeholder's parent chain, where the content's layout slot is, so
/// backgrounds and actions behave as if the content were still there.
private let liftedWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    func slotParent() -> HWND? {
        guard let hwnd, let layer = win32LiftedLayer(lifted: hwnd) else { return nil }
        return GetParent(layer.placeholder)
    }
    switch uMsg {
    case liftRegionMessage:
        if let hwnd, let layer = win32LiftedLayer(lifted: hwnd) { win32UpdateLiftedRegion(layer) }
        return 0
    case UINT(WM_TIMER) where wParam == WPARAM(liftAnimationTimerID):
        if let hwnd, let layer = win32LiftedLayer(lifted: hwnd) { tickLiftAnimation(layer) }
        return 0
    case UINT(WM_NCHITTEST):
        // The outset only draws (a blur's spread): clicks there go to the
        // views beneath.
        if let hwnd, let layer = win32LiftedLayer(lifted: hwnd), layer.geometry.outset > 0,
           !win32PointIsOverSlot(layer, lParam: lParam) {
            return LRESULT(HTTRANSPARENT)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    case UINT(WM_ERASEBKGND):
        // The background behind the slot, over the whole lifted window.
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        if let parent = slotParent(), let hwnd, let layer = win32LiftedLayer(lifted: hwnd),
           let brush = HBRUSH(bitPattern: Int(win32SolidSlotAnswer(
               SendMessageW(parent, UINT(WM_CTLCOLORSTATIC), wParam, LPARAM(Int(bitPattern: layer.placeholder))),
               layer))) {
            FillRect(hdc, &rect, brush)
        } else {
            FillRect(hdc, &rect, GetSysColorBrush(COLOR_WINDOW))
        }
        return 1
    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        // A hollow answer means "what is further up": up from the slot, not
        // from this window, whose parent is the lift root.
        if let parent = slotParent(), let hwnd, let layer = win32LiftedLayer(lifted: hwnd) {
            return win32SolidSlotAnswer(SendMessageW(parent, uMsg, wParam, lParam), layer)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    case UINT(WM_COMMAND), UINT(WM_NOTIFY), UINT(WM_HSCROLL), UINT(WM_VSCROLL):
        if let parent = slotParent() { return SendMessageW(parent, uMsg, wParam, lParam) }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

/// The windows of the views inside `hwnd`: its children and, at a lifted
/// layer's placeholder, the lifted window, which lives under the lift
/// root. Gestures installed over a view reach what it lifted.
func win32ViewChildren(of hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    if let layer = liftedLayers[hwnd], IsWindow(layer.lifted), GetParent(layer.lifted) != hwnd {
        result.append(layer.lifted)
    }
    return result
}

/// The window of the view around `hwnd`: from a lifted window, its
/// placeholder, where its view is laid out.
func win32ViewParent(of hwnd: HWND) -> HWND? {
    if let layer = layersByLifted[hwnd], IsWindow(layer.placeholder) { return layer.placeholder }
    return GetParent(hwnd)
}

/// Whether `hwnd` is a lifted window or a halo: drawn above the views in
/// its root.
func win32IsLiftedOverlay(_ hwnd: HWND) -> Bool {
    layersByLifted[hwnd] != nil || layersByHalo[hwnd] != nil
}

/// Solid brushes for what is behind lifted slots, by color.
let win32SlotBrushes = Win32RecentBrushes()

/// `answer` from the slot's parent, or, when it's hollow, a solid brush of
/// the color behind the layer's placeholder.
private func win32SolidSlotAnswer(_ answer: LRESULT, _ layer: Win32LiftedLayer) -> LRESULT {
    var logBrush = LOGBRUSH()
    guard answer != 0, let brush = HBRUSH(bitPattern: Int(answer)),
          GetObjectW(brush, Int32(MemoryLayout<LOGBRUSH>.size), &logBrush) > 0,
          logBrush.lbStyle == UINT(BS_NULL) else { return answer }
    let c = inheritedBackgroundColor(for: layer.placeholder)
    let ref = win32_RGB(UInt8((c.r * 255).rounded()), UInt8((c.g * 255).rounded()), UInt8((c.b * 255).rounded()))
    return LRESULT(Int(bitPattern: win32SlotBrushes.brush(ref)))
}

// MARK: - Halos

/// A per-pixel see-through window (`UpdateLayeredWindow`) just below a
/// lifted window and above the views around it, as large as the lifted
/// window plus `reach` on every side: a shadow drawn there lets its
/// neighbors show through, and clicks pass through it. A layered window's
/// children don't draw, so the content stays in the lifted window above.
/// Needs `win32LayeredChildrenSupported`
/// (docs/proposals/win32-native-control-effects.md, phase 2).
final class Win32LiftHalo {
    let hwnd: HWND
    /// Logical points past the lifted window on every side.
    var reach: Double
    /// Premultiplied BGRA pixels, top-down, for a lifted window of
    /// `width` × `height` pixels with `reach` pixels around it.
    let render: (_ width: Int, _ height: Int, _ reach: Int) -> [UInt32]
    fileprivate var drawnSize = SIZE(cx: 0, cy: 0)
    /// The pixels last pushed, and their width (for tests).
    fileprivate(set) var lastPushed: (pixels: [UInt32], width: Int) = ([], 0)

    fileprivate init(hwnd: HWND, reach: Double, render: @escaping (Int, Int, Int) -> [UInt32]) {
        self.hwnd = hwnd
        self.reach = reach
        self.render = render
    }
}

private let liftHaloClassName: UnsafePointer<WCHAR> = wideLiteral("SwiftUILiftHalo")
private var liftHaloClassRegistered = false

/// Adds a halo below `layer`'s lifted window and draws it.
func win32AttachHalo(to layer: Win32LiftedLayer, reach: Double,
                     render: @escaping (_ width: Int, _ height: Int, _ reach: Int) -> [UInt32]) {
    guard let parent = GetParent(layer.lifted) else { return }
    let hInstance = GetModuleHandleW(nil)
    if !liftHaloClassRegistered {
        liftHaloClassRegistered = true
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = liftHaloWndProc
        wc.hInstance = hInstance
        wc.lpszClassName = liftHaloClassName
        RegisterClassExW(&wc)
    }
    guard let hwnd = CreateWindowExW(DWORD(WS_EX_LAYERED), liftHaloClassName, nil, DWORD(WS_CHILD),
                                     0, 0, 0, 0, parent, nil, hInstance, nil) else { return }
    layer.halo = Win32LiftHalo(hwnd: hwnd, reach: reach, render: render)
    layersByHalo[hwnd] = layer
    win32SyncLiftedLayer(layer)
}

private func win32SyncHalo(_ halo: Win32LiftHalo, layer: Win32LiftedLayer, root: HWND,
                           origin: POINT, size: SIZE, visible: Bool) {
    guard IsWindow(halo.hwnd) else { return }
    if GetParent(halo.hwnd) != root { SetParent(halo.hwnd, root) }
    let reach = px(halo.reach, for: root)
    let full = SIZE(cx: size.cx + 2 * reach, cy: size.cy + 2 * reach)
    // Just below the lifted window: above the views it draws over.
    SetWindowPos(halo.hwnd, layer.lifted, origin.x - reach, origin.y - reach, full.cx, full.cy,
                 UINT(SWP_NOACTIVATE) | UINT(visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW))
    guard full.cx > 0, full.cy > 0, full.cx != halo.drawnSize.cx || full.cy != halo.drawnSize.cy else { return }
    halo.drawnSize = full
    win32PushHalo(halo, pixels: halo.render(Int(size.cx), Int(size.cy), Int(reach)),
                  width: Int(full.cx), height: Int(full.cy))
}

/// Halo pushes so far, for tests.
nonisolated(unsafe) var win32HaloPushCount = 0

/// Shows `width` × `height` premultiplied BGRA pixels (top-down) in a halo.
func win32PushHalo(_ halo: Win32LiftHalo, pixels: [UInt32], width: Int, height: Int) {
    guard IsWindow(halo.hwnd), width > 0, height > 0, pixels.count == width * height else { return }
    win32HaloPushCount += 1
    let changed = halo.lastPushed.width != width || halo.lastPushed.pixels != pixels
    halo.lastPushed = (pixels, width)
    var pixels = pixels
    let full = SIZE(cx: LONG(width), cy: LONG(height))
    let screen = GetDC(nil)
    defer { ReleaseDC(nil, screen) }
    guard let memory = CreateCompatibleDC(screen) else { return }
    defer { DeleteDC(memory) }
    var info = BITMAPINFO()
    info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    info.bmiHeader.biWidth = LONG(full.cx)
    info.bmiHeader.biHeight = -LONG(full.cy)  // top-down rows
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = DWORD(BI_RGB)
    var bits: UnsafeMutableRawPointer?
    guard let dib = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return }
    defer { DeleteObject(dib) }
    pixels.withUnsafeMutableBytes { bits.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    let previous = SelectObject(memory, dib)
    defer { SelectObject(memory, previous) }
    var bitmapSize = full, source = POINT(x: 0, y: 0)
    var blend = BLENDFUNCTION(BlendOp: BYTE(AC_SRC_OVER), BlendFlags: 0, SourceConstantAlpha: 255,
                              AlphaFormat: BYTE(AC_SRC_ALPHA))
    UpdateLayeredWindow(halo.hwnd, screen, nil, &bitmapSize, memory, &source, 0, &blend, DWORD(ULW_ALPHA))
    // An effect around it draws from snapshots: it needs a new one. Not
    // for a push made while a snapshot is printed, which would ask again.
    if changed, win32SnapshotTarget == nil, let parent = GetParent(halo.hwnd) { win32SubtreeChanged(parent) }
}

/// Draws the halo's last pixels into `hdc`, for an outer effect's
/// snapshot (a layered window's pixels aren't printed otherwise).
private func printHalo(_ hwnd: HWND, into hdc: HDC?) {
    guard let hdc, let halo = haloForWindow(hwnd) else { return }
    let (pixels, width) = halo.lastPushed
    guard width > 0, !pixels.isEmpty else { return }
    let height = pixels.count / width
    guard let memory = CreateCompatibleDC(hdc) else { return }
    defer { DeleteDC(memory) }
    var info = BITMAPINFO()
    info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    info.bmiHeader.biWidth = LONG(width)
    info.bmiHeader.biHeight = -LONG(height)
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = DWORD(BI_RGB)
    var bits: UnsafeMutableRawPointer?
    guard let dib = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return }
    defer { DeleteObject(dib) }
    var copy = pixels
    copy.withUnsafeMutableBytes { bits.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    let previous = SelectObject(memory, dib)
    defer { SelectObject(memory, previous) }
    let blend = BLENDFUNCTION(BlendOp: BYTE(AC_SRC_OVER), BlendFlags: 0, SourceConstantAlpha: 255,
                              AlphaFormat: BYTE(AC_SRC_ALPHA))
    _ = GdiAlphaBlend(hdc, 0, 0, Int32(width), Int32(height), memory, 0, 0, Int32(width), Int32(height), blend)
}

/// Whether `hwnd` is a lifted layer's halo.
func win32IsLiftHalo(_ hwnd: HWND) -> Bool { haloForWindow(hwnd) != nil }

private func haloForWindow(_ hwnd: HWND) -> Win32LiftHalo? { layersByHalo[hwnd]?.halo }

private let liftHaloWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_NCHITTEST):
        // A transformed native control moves under the cursor first
        // (Win32NativeEffect.swift); the halo itself only draws.
        if let hwnd { win32NativeEffectHaloHitTest(hwnd, lParam: lParam) }
        return LRESULT(HTTRANSPARENT)
    case UINT(WM_PRINT), UINT(WM_PRINTCLIENT):
        if let hwnd { printHalo(hwnd, into: HDC(bitPattern: Int(bitPattern: UInt(wParam)))) }
        return 0
    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

