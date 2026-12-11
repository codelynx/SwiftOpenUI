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
// Every placement in this module goes through the `SetWindowPos` and
// `DeferWindowPos` below, which shadow WinSDK's (a test fails on a direct
// `WinSDK.SetWindowPos`, `WinSDK.DeferWindowPos` or `MoveWindow` elsewhere).
// While no ScrollView is in tall mode, a placement in 16-bit range is a
// straight pass-through, as before tall mode existed. Logical positions live
// in a table on the ScrollView's state (`Win32TallTable`), not in window
// properties, so nothing is left on a window when it is destroyed.

/// A tall container is shifted only when its top is more than this far above
/// the visible area; the shift keeps its top within `win32TallQuantum` of it.
let win32TallBound: Int32 = 16384
/// Shifts are multiples of this, so scrolling moves one window most of the
/// time and re-places a tall container's children only every 8,192 px.
let win32TallQuantum: Int32 = 8192
/// Windows caps a window's width and height at 65,535 px: content taller
/// than this is cut off even in tall mode.
let win32MaxWindowExtent: Int32 = 65535

/// How many ScrollViews are in tall mode (internal for tests). While it is
/// 0, a placement in 16-bit range takes WinSDK's path with no extra work.
var win32TallScrollViewCount = 0

/// Where a tall-mode ScrollView's content windows are: kept on its state,
/// so it goes away with it.
final class Win32TallTable {
    struct Placement {
        /// The y layout gave the window in its parent.
        var logicalY: Int32
        /// The y it was placed at (after any shift and Windows' clamp).
        /// When the window is no longer there, it was moved by a plain
        /// placement, and its actual y is its logical one.
        var placedY: Int32
        /// Its shift as a tall container (0 for others).
        var shift: Int32 = 0
    }

    private(set) var placements: [HWND: Placement] = [:]
    /// The children of a container taller than `win32TallBound`, by
    /// container: the only ones a scroll can move without a shift change.
    /// Dropped when any child of the container is placed.
    var tallChildren: [HWND: [HWND]] = [:]
    private var pruneAt = 4096

    func placement(of hwnd: HWND) -> Placement? { placements[hwnd] }

    func record(_ hwnd: HWND, logicalY: Int32, placedY: Int32, shift: Int32? = nil) {
        let keptShift = shift ?? placements[hwnd]?.shift ?? 0
        placements[hwnd] = Placement(logicalY: logicalY, placedY: win32Clamp16(placedY), shift: keptShift)
        if placements.count > pruneAt {
            placements = placements.filter { IsWindow($0.key) }
            tallChildren = tallChildren.filter { IsWindow($0.key) }
            pruneAt = max(4096, placements.count * 2)
        }
    }

    /// `hwnd`'s logical y, given its actual y in its parent.
    func logicalY(of hwnd: HWND, actualY: Int32) -> Int32 {
        guard let entry = placements[hwnd], entry.placedY == actualY else { return actualY }
        return entry.logicalY
    }

    func shift(of hwnd: HWND) -> Int32 { placements[hwnd]?.shift ?? 0 }
}

/// Where Windows puts a child asked to go to `y`.
func win32Clamp16(_ y: Int32) -> Int32 { min(max(y, -32768), 32767) }

/// Where `hwnd`'s client origin is on screen.
private func clientOrigin(_ hwnd: HWND) -> POINT {
    var point = POINT(x: 0, y: 0)
    ClientToScreen(hwnd, &point)
    return point
}

/// `hwnd`'s actual y in its parent's client area.
private func actualY(of hwnd: HWND, in parent: HWND) -> Int32 {
    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    return rect.top - clientOrigin(parent).y
}

/// `hwnd`'s logical y in `content`'s client area (`content` being a
/// ScrollView's content window above it), or nil when `content` isn't above
/// it. Equals the on-screen offset except in tall content, where it is the
/// position past 32,767 px that layout gave it.
func win32LogicalOffsetY(of hwnd: HWND, in content: HWND, state: ScrollViewState) -> Int32? {
    var y: Int32 = 0
    var window = hwnd
    while window != content {
        guard let parent = GetParent(window) else { return nil }
        y += state.tallTable.logicalY(of: window, actualY: actualY(of: window, in: parent))
        window = parent
    }
    return y
}

/// The class atom of ScrollView windows, set when the class is registered.
var win32ScrollViewClassAtom: ATOM = 0

private func isScrollViewWindow(_ hwnd: HWND) -> Bool {
    win32ScrollViewClassAtom != 0 && GetClassWord(hwnd, GCW_ATOM) == win32ScrollViewClassAtom
}

/// The nearest ScrollView at or above `window`, with its state.
private func enclosingScrollView(from window: HWND) -> (HWND, ScrollViewState)? {
    var current: HWND? = window
    while let w = current {
        if isScrollViewWindow(w) {
            guard let state = winScrollViewState(of: w) else { return nil }
            return (w, state)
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

/// Clip `hwnd` to its logical extent: a window shifted by `shift` reaches
/// that far past its logical bottom.
private func applyRegion(_ hwnd: HWND, _ shift: Int32, old: Int32, width: Int32, height: Int32, sizeChanged: Bool) {
    if shift != 0, shift != old || sizeChanged {
        SetWindowRgn(hwnd, CreateRectRgn(0, 0, width, max(0, height - shift)), true)
    } else if shift == 0, old != 0 {
        SetWindowRgn(hwnd, nil, true)
    }
}

/// Re-place `parent`'s children after it moved or its shift changed.
/// `trueTop` and `actualTop` are `parent`'s logical and actual top in the
/// ScrollView's client area. With an unchanged shift only tall children can
/// need a new place (their own shift follows their top), and those are
/// cached per container, so a scroll step doesn't query every row; after a
/// shift change every child moves by it, in one deferred batch.
private func updateTallChildren(of parent: HWND, trueTop: Int32, actualTop: Int32,
                                shiftChanged: Bool, table: Win32TallTable) {
    let origin = clientOrigin(parent)
    let candidates: [HWND]
    var collectsTall = false
    if !shiftChanged, let cached = table.tallChildren[parent],
       cached.allSatisfy({ IsWindow($0) && GetParent($0) == parent }) {
        candidates = cached
    } else {
        var all: [HWND] = []
        var next = GetWindow(parent, UINT(GW_CHILD))
        while let child = next {
            all.append(child)
            next = GetWindow(child, UINT(GW_HWNDNEXT))
        }
        candidates = all
        collectsTall = true
    }

    var tallKids: [HWND] = []
    var batch: [(hwnd: HWND, x: Int32, y: Int32)] = []
    for child in candidates {
        var rect = RECT()
        GetWindowRect(child, &rect)
        let height = rect.bottom - rect.top
        let tall = height > win32TallBound
        if tall { tallKids.append(child) }
        guard shiftChanged || tall else { continue }
        let actualRel = rect.top - origin.y
        let logical = table.logicalY(of: child, actualY: actualRel)
        let top = trueTop + logical
        let old = table.shift(of: child)
        let shift = tallShift(top: top, height: height, isContainer: tall && isTallContainer(child))
        let actual = top + shift
        let rel = actual - actualTop
        // Before the move: layout run by it places the grandchildren with
        // the new shift.
        table.record(child, logicalY: logical, placedY: rel, shift: shift)
        applyRegion(child, shift, old: old, width: rect.right - rect.left, height: height, sizeChanged: false)
        if tall || shift != old {
            // Its children are placed from where it is: move it now.
            if rel != actualRel {
                WinSDK.SetWindowPos(child, nil, rect.left - origin.x, rel, 0, 0,
                                    UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE))
            }
            updateTallChildren(of: child, trueTop: top, actualTop: actual,
                               shiftChanged: shift != old, table: table)
        } else if rel != actualRel {
            batch.append((child, rect.left - origin.x, rel))
        }
    }
    if collectsTall { table.tallChildren[parent] = tallKids }
    guard !batch.isEmpty else { return }
    let flags = UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE)
    var hdwp = BeginDeferWindowPos(Int32(batch.count))
    for move in batch {
        guard let pending = hdwp else { break }
        hdwp = WinSDK.DeferWindowPos(pending, move.hwnd, nil, move.x, move.y, 0, 0, flags)
    }
    if let hdwp, EndDeferWindowPos(hdwp) { return }
    // A batch can fail (out of memory): place them one by one.
    for move in batch {
        WinSDK.SetWindowPos(move.hwnd, nil, move.x, move.y, 0, 0, flags)
    }
}

/// Every window placement in this module: WinSDK's `SetWindowPos`, keeping
/// logical positions apart from actual ones in tall ScrollView content
/// (#292). See the top of this file.
@discardableResult
func SetWindowPos(_ hWnd: HWND?, _ hWndInsertAfter: HWND?, _ X: Int32, _ Y: Int32,
                  _ cx: Int32, _ cy: Int32, _ uFlags: UINT) -> Bool {
    let moves = uFlags & UINT(SWP_NOMOVE) == 0
    let outOfRange = moves && Y != win32Clamp16(Y)
    guard win32TallScrollViewCount > 0 || outOfRange,
          let hwnd = hWnd, GetWindowLongW(hwnd, GWL_STYLE) & LONG(WS_CHILD) != 0,
          let parent = GetParent(hwnd), let (scrollView, state) = enclosingScrollView(from: parent) else {
        return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
    }
    let table = state.tallTable
    guard state.isTall else {
        // Not tall yet: content is laid out before its ScrollView knows its
        // height. Keep where layout put a window Windows will clamp.
        if outOfRange { table.record(hwnd, logicalY: Y, placedY: Y) }
        return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
    }
    table.tallChildren[parent] = nil

    // The parent's logical and actual top in the ScrollView's client area.
    let viewOrigin = clientOrigin(scrollView)
    let parentOrigin = clientOrigin(parent)
    let actualParentTop = parentOrigin.y - viewOrigin.y
    let trueParentTop = actualParentTop - table.shift(of: parent)

    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    let resizes = uFlags & UINT(SWP_NOSIZE) == 0
    let width = resizes ? cx : rect.right - rect.left
    let height = resizes ? cy : rect.bottom - rect.top
    let logical = moves ? Y : table.logicalY(of: hwnd, actualY: rect.top - parentOrigin.y)
    let top = trueParentTop + logical
    let old = table.shift(of: hwnd)
    let shift = tallShift(top: top, height: height,
                          isContainer: height > win32TallBound && isTallContainer(hwnd))
    let actual = top + shift
    let sizeChanged = resizes && (width != rect.right - rect.left || height != rect.bottom - rect.top)
    // Before the move: layout run by it places the children with the new
    // shift.
    table.record(hwnd, logicalY: logical, placedY: actual - actualParentTop, shift: shift)
    applyRegion(hwnd, shift, old: old, width: width, height: height, sizeChanged: sizeChanged)

    var flags = uFlags
    var x = X
    if !moves, shift != old {
        // Only resized, but its shift moves it.
        flags &= ~UINT(SWP_NOMOVE)
        x = rect.left - parentOrigin.x
    }
    let result = WinSDK.SetWindowPos(hwnd, hWndInsertAfter, x, actual - actualParentTop, cx, cy, flags)
    if height > win32TallBound || shift != old {
        updateTallChildren(of: hwnd, trueTop: top, actualTop: actual, shiftChanged: shift != old, table: table)
    }
    return result
}

/// `DeferWindowPos` for the rows of a lazy stack or grid: in tall content,
/// placed as `SetWindowPos` places a window that isn't a tall container.
func DeferWindowPos(_ hWinPosInfo: HDWP?, _ hWnd: HWND?, _ hWndInsertAfter: HWND?,
                    _ x: Int32, _ y: Int32, _ cx: Int32, _ cy: Int32, _ uFlags: UINT) -> HDWP? {
    let moves = uFlags & UINT(SWP_NOMOVE) == 0
    let outOfRange = moves && y != win32Clamp16(y)
    guard win32TallScrollViewCount > 0 || outOfRange, moves,
          let hwnd = hWnd, let parent = GetParent(hwnd),
          let (_, state) = enclosingScrollView(from: parent) else {
        return WinSDK.DeferWindowPos(hWinPosInfo, hWnd, hWndInsertAfter, x, y, cx, cy, uFlags)
    }
    let table = state.tallTable
    let placed = state.isTall ? y - table.shift(of: parent) : y
    if state.isTall || outOfRange {
        if state.isTall { table.tallChildren[parent] = nil }
        table.record(hwnd, logicalY: y, placedY: placed)
    }
    return WinSDK.DeferWindowPos(hWinPosInfo, hWnd, hWndInsertAfter, x, placed, cx, cy, uFlags)
}
