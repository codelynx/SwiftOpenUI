import WinSDK
import CWin32
import CWin32Bridge

// MARK: - Tall ScrollView content (#292)
//
// Windows keeps a child window's position within 16 bits of its parent's
// origin (-32768...32767 px): `SetWindowPos` clamps anything further. A
// non-virtual ScrollView scrolls by moving one content window as tall as
// its content, so content past 32,767 px used to stay blank.
//
// When a ScrollView's content is taller than that ("tall mode"), each
// window's *logical* position (the one layout asked for) is kept apart from
// its *actual* one:
//
// - A tall container (taller than `win32TallBound`, with children) whose top
//   is far above the visible area is shifted down by `d` px, a multiple of
//   `win32TallQuantum`, so it stays within reach of the visible area. Its
//   children are placed `d` px higher in it, so on screen every window that
//   can be seen is exactly where its logical position puts it. A window
//   region clips the shifted container to its logical extent, so the part
//   moved past its bottom neither paints nor takes clicks.
// - Windows far from the visible area may still clamp; they stay out of view
//   (the visible area must be under ~16,000 px tall).
//
// Every placement in this module goes through the `SetWindowPos` below, which
// shadows WinSDK's. Until some placement is out of 16-bit range it is a
// straight pass-through, so apps without tall content take the same path as
// before. After that it records each window's logical y (a window property)
// and, inside tall content, applies the shifts.

/// A tall container is shifted only when its top is more than this far above
/// the visible area; the shift keeps its top within `win32TallQuantum` of it.
let win32TallBound: Int32 = 16384
/// Shifts are multiples of this, so scrolling moves one window most of the
/// time and re-places a tall container's children only every 8,192 px.
let win32TallQuantum: Int32 = 8192
/// Windows caps a window's width and height at 65,535 px: content taller
/// than this is cut off even in tall mode.
let win32MaxWindowExtent: Int32 = 65535

/// Set once any window was placed out of 16-bit range (internal for tests):
/// from then on placements record logical positions.
var win32TallPlacementSeen = false

private func makeTallPropName(_ name: String) -> UnsafePointer<WCHAR> {
    name.withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}

private let logicalYProp = makeTallPropName("SwiftUILogicalY")
private let shiftYProp = makeTallPropName("SwiftUITallShiftY")

private func encodeProp(_ value: Int32) -> HANDLE? {
    HANDLE(bitPattern: (Int(value) << 1) | 1)
}

private func decodeProp(_ handle: HANDLE?) -> Int32? {
    guard let handle else { return nil }
    return Int32(truncatingIfNeeded: Int(bitPattern: handle) >> 1)
}

private func setLogicalY(_ hwnd: HWND, _ y: Int32) {
    SetPropW(hwnd, logicalYProp, encodeProp(y))
}

/// The shift `hwnd` has as a tall container (0 when it has none).
func win32TallShift(of hwnd: HWND) -> Int32 {
    guard win32TallPlacementSeen else { return 0 }
    return decodeProp(GetPropW(hwnd, shiftYProp)) ?? 0
}

/// Where `hwnd`'s client origin is on screen.
private func clientOrigin(_ hwnd: HWND) -> POINT {
    var point = POINT(x: 0, y: 0)
    ClientToScreen(hwnd, &point)
    return point
}

/// `hwnd`'s logical y in its parent: where layout put it, whatever Windows
/// clamped it to or a tall container's shift moved it to.
func win32LogicalY(of hwnd: HWND) -> Int32 {
    if win32TallPlacementSeen, let y = decodeProp(GetPropW(hwnd, logicalYProp)) { return y }
    guard let parent = GetParent(hwnd) else { return 0 }
    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    return rect.top - clientOrigin(parent).y
}

/// `hwnd`'s logical y in `ancestor`'s client area, or nil when `ancestor`
/// isn't above it. Equals the on-screen offset except in tall content,
/// where it is the position past 32,767 px that layout gave it.
func win32LogicalOffsetY(of hwnd: HWND, in ancestor: HWND) -> Int32? {
    var y: Int32 = 0
    var window = hwnd
    while window != ancestor {
        guard let parent = GetParent(window) else { return nil }
        y += win32LogicalY(of: window)
        window = parent
    }
    return y
}

/// The class atom of ScrollView windows, set when the class is registered.
var win32ScrollViewClassAtom: ATOM = 0

private func isScrollViewWindow(_ hwnd: HWND) -> Bool {
    win32ScrollViewClassAtom != 0 && GetClassWord(hwnd, GCW_ATOM) == win32ScrollViewClassAtom
}

/// The ScrollView whose content `window` is in (or that `window` is), when
/// that ScrollView is in tall mode.
private func tallScrollView(from window: HWND) -> HWND? {
    var current: HWND? = window
    while let w = current {
        if isScrollViewWindow(w) {
            return winScrollViewState(of: w)?.isTall == true ? w : nil
        }
        current = GetParent(w)
    }
    return nil
}

/// The shift a window gets at logical top `top` (in the ScrollView's client
/// area) with height `height`: none unless it is a tall container whose top
/// is more than `win32TallBound` above the visible area.
private func tallShift(top: Int32, height: Int32, isContainer: Bool) -> Int32 {
    guard isContainer, height > win32TallBound, top < -win32TallBound else { return 0 }
    let needed = -win32TallBound - top
    return (needed + win32TallQuantum - 1) / win32TallQuantum * win32TallQuantum
}

private func isTallContainer(_ hwnd: HWND) -> Bool {
    GetWindow(hwnd, UINT(GW_CHILD)) != nil && !isScrollViewWindow(hwnd)
}

/// Record `hwnd`'s shift, and clip it to its logical extent: a shifted
/// window reaches `shift` px past its logical bottom.
private func applyShift(_ hwnd: HWND, _ shift: Int32, old: Int32, width: Int32, height: Int32, sizeChanged: Bool) {
    if shift != old {
        SetPropW(hwnd, shiftYProp, encodeProp(shift))
    }
    if shift != 0, shift != old || sizeChanged {
        SetWindowRgn(hwnd, CreateRectRgn(0, 0, width, max(0, height - shift)), true)
    } else if shift == 0, old != 0 {
        SetWindowRgn(hwnd, nil, true)
    }
}

/// Re-place `parent`'s children after it moved or its shift changed.
/// `trueTop` and `actualTop` are `parent`'s logical and actual top in the
/// ScrollView's client area. With an unchanged shift only tall children can
/// need a new place (their own shift follows their top); otherwise every
/// child moves by the change.
private func updateTallChildren(of parent: HWND, trueTop: Int32, actualTop: Int32, shiftChanged: Bool) {
    let origin = clientOrigin(parent)
    var next = GetWindow(parent, UINT(GW_CHILD))
    while let child = next {
        next = GetWindow(child, UINT(GW_HWNDNEXT))
        var rect = RECT()
        GetWindowRect(child, &rect)
        let height = rect.bottom - rect.top
        let tall = height > win32TallBound
        guard shiftChanged || tall else { continue }
        let actualRel = rect.top - origin.y
        let logical = decodeProp(GetPropW(child, logicalYProp)) ?? actualRel
        let top = trueTop + logical
        let old = win32TallShift(of: child)
        let shift = tallShift(top: top, height: height, isContainer: tall && isTallContainer(child))
        let actual = top + shift
        // Before the move: layout run by it places the grandchildren with
        // the new shift.
        applyShift(child, shift, old: old, width: rect.right - rect.left, height: height, sizeChanged: false)
        if actual - actualTop != actualRel {
            setLogicalY(child, logical)
            WinSDK.SetWindowPos(child, nil, rect.left - origin.x, actual - actualTop, 0, 0,
                                UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE))
        }
        if tall || shift != old {
            updateTallChildren(of: child, trueTop: top, actualTop: actual, shiftChanged: shift != old)
        }
    }
}

/// Every window placement in this module: WinSDK's `SetWindowPos`, keeping
/// logical positions apart from actual ones in tall ScrollView content
/// (#292). See the top of this file.
@discardableResult
func SetWindowPos(_ hWnd: HWND?, _ hWndInsertAfter: HWND?, _ X: Int32, _ Y: Int32,
                  _ cx: Int32, _ cy: Int32, _ uFlags: UINT) -> Bool {
    let moves = uFlags & UINT(SWP_NOMOVE) == 0
    if !win32TallPlacementSeen {
        if !moves || (Y >= -32768 && Y <= 32767) {
            return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
        }
        win32TallPlacementSeen = true
    }
    guard let hwnd = hWnd, let parent = GetParent(hwnd),
          GetWindowLongW(hwnd, GWL_STYLE) & LONG(WS_CHILD) != 0 else {
        return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
    }
    if moves { setLogicalY(hwnd, Y) }
    guard let scrollView = tallScrollView(from: parent) else {
        return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
    }

    // The parent's logical and actual top in the ScrollView's client area.
    let viewOrigin = clientOrigin(scrollView)
    let parentOrigin = clientOrigin(parent)
    let actualParentTop = parentOrigin.y - viewOrigin.y
    let trueParentTop = actualParentTop - win32TallShift(of: parent)

    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    let resizes = uFlags & UINT(SWP_NOSIZE) == 0
    let width = resizes ? cx : rect.right - rect.left
    let height = resizes ? cy : rect.bottom - rect.top
    let logical = moves ? Y : (decodeProp(GetPropW(hwnd, logicalYProp)) ?? rect.top - parentOrigin.y)
    let top = trueParentTop + logical
    let old = win32TallShift(of: hwnd)
    let shift = tallShift(top: top, height: height,
                          isContainer: height > win32TallBound && isTallContainer(hwnd))
    let actual = top + shift
    let sizeChanged = resizes && (width != rect.right - rect.left || height != rect.bottom - rect.top)
    applyShift(hwnd, shift, old: old, width: width, height: height, sizeChanged: sizeChanged)

    var flags = uFlags
    var x = X
    if !moves, shift != old {
        // Only resized, but its shift moves it.
        flags &= ~UINT(SWP_NOMOVE)
        x = rect.left - parentOrigin.x
        setLogicalY(hwnd, logical)
    }
    let result = WinSDK.SetWindowPos(hwnd, hWndInsertAfter, x, actual - actualParentTop, cx, cy, flags)
    if height > win32TallBound || shift != old {
        updateTallChildren(of: hwnd, trueTop: top, actualTop: actual, shiftChanged: shift != old)
    }
    return result
}

/// `DeferWindowPos` for the rows of a lazy stack or grid: in tall content,
/// placed as `SetWindowPos` places a window that isn't a tall container.
func DeferWindowPos(_ hWinPosInfo: HDWP?, _ hWnd: HWND?, _ hWndInsertAfter: HWND?,
                    _ x: Int32, _ y: Int32, _ cx: Int32, _ cy: Int32, _ uFlags: UINT) -> HDWP? {
    guard win32TallPlacementSeen || y < -32768 || y > 32767,
          uFlags & UINT(SWP_NOMOVE) == 0, let hwnd = hWnd, let parent = GetParent(hwnd) else {
        return WinSDK.DeferWindowPos(hWinPosInfo, hWnd, hWndInsertAfter, x, y, cx, cy, uFlags)
    }
    win32TallPlacementSeen = true
    setLogicalY(hwnd, y)
    return WinSDK.DeferWindowPos(hWinPosInfo, hWnd, hWndInsertAfter, x, y - win32TallShift(of: parent),
                                 cx, cy, uFlags)
}
