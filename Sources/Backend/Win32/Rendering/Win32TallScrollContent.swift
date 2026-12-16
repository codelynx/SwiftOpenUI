import WinSDK
import CWin32
import CWin32Bridge

// MARK: - Tall and wide ScrollView content (#292, #435)
//
// Windows keeps a child window's position within 16 bits of its parent's
// origin (-32768...32767 px): `SetWindowPos` clamps anything further. A
// non-virtual ScrollView scrolls by moving one content window as large as
// its content, so content past 32,767 px used to stay blank.
//
// When a ScrollView's content is taller than that ("tall mode", y) or wider
// ("wide mode", x), each window's *logical* position (the one layout asked
// for) is kept apart from its *actual* one, on that axis:
//
// - A large container (longer than `win32TallBound` on the axis, with
//   children) whose leading edge is far before the visible area is shifted
//   forward by `d` px, a multiple of `win32TallQuantum`, so it stays within
//   reach of the visible area. Its children are placed `d` px back in it, so
//   on screen every window that can be seen is exactly where its logical
//   position puts it. A window region clips the shifted container to its
//   logical extent, on both axes at once, so the part moved past its trailing
//   edge neither paints nor takes clicks.
// - Windows far from the visible area may still clamp; they stay out of view
//   (the visible area must be under ~16,000 px tall).
//
// Windows also caps a window's width and height at 65,535 px
// (`win32MaxWindowExtent`), so content past that point used to be cut off
// (#436). A window asked to be larger keeps its *logical* size (the one
// layout asked for) in `win32OversizedWindows`, and the `GetWindowRect` and
// `GetClientRect` below report it, so layout, scroll ranges and the regions
// above see the whole content. The window itself stays 65,535 px long; a
// large container is shifted to within `win32TallQuantum` past
// `win32TallBound` of the visible area, so that much of it still covers the
// visible area. Only windows that can be seen need to be drawn.
//
// Every placement in this module goes through the `SetWindowPos` and
// `DeferWindowPos` below, which shadow WinSDK's (a test fails on a direct
// `WinSDK.SetWindowPos`, `WinSDK.DeferWindowPos` or `MoveWindow` elsewhere).
// Every size read goes through the `GetWindowRect` and `GetClientRect`
// below, the same way.
// While no ScrollView is in tall mode, a placement in 16-bit range is a
// straight pass-through, as before tall mode existed. Logical positions live
// in a table on the ScrollView's state (`Win32TallTable`), not in window
// properties, so nothing is left on a window when it is destroyed.

/// A large container is shifted only when its leading edge is more than this
/// far before the visible area; the shift keeps its top within `win32TallQuantum` of it.
let win32TallBound: Int32 = 16384
/// Shifts are multiples of this, so scrolling moves one window most of the
/// time and re-places a tall container's children only every 8,192 px.
let win32TallQuantum: Int32 = 8192
/// Windows caps a window's width and height at 65,535 px: a window asked to
/// be larger keeps its logical size apart (#436).
let win32MaxWindowExtent: Int32 = 65535

/// The logical size of each window that was asked to be larger than
/// `win32MaxWindowExtent` on an axis (#436); empty almost always, so a size
/// read checks it at no cost. An entry stays while the window's actual size
/// is resized within the cap; entries for destroyed windows are pruned.
var win32OversizedWindows: [HWND: (width: Int32, height: Int32)] = [:]
private var oversizedPruneAt = 256

/// Keep or drop `hwnd`'s logical size after it is sized to `cx` x `cy`.
private func recordSize(_ hwnd: HWND, _ cx: Int32, _ cy: Int32) {
    if cx > win32MaxWindowExtent || cy > win32MaxWindowExtent {
        win32OversizedWindows[hwnd] = (cx, cy)
        if win32OversizedWindows.count > oversizedPruneAt {
            win32OversizedWindows = win32OversizedWindows.filter { IsWindow($0.key) }
            oversizedPruneAt = max(256, win32OversizedWindows.count * 2)
        }
    } else if !win32OversizedWindows.isEmpty {
        win32OversizedWindows[hwnd] = nil
    }
}

/// How much longer than its actual size `hwnd` is, logically, on each axis:
/// on an axis where it was asked to be larger than the cap and is at the
/// cap, the difference; otherwise zero (a window being resized, or a handle
/// reused for a new window, reads as it is).
private func oversize(_ hwnd: HWND, actual rect: RECT) -> Win32Offset {
    guard let logical = win32OversizedWindows[hwnd] else { return .zero }
    let width = rect.right - rect.left, height = rect.bottom - rect.top
    return Win32Offset(
        x: logical.width > win32MaxWindowExtent && width == win32MaxWindowExtent ? logical.width - width : 0,
        y: logical.height > win32MaxWindowExtent && height == win32MaxWindowExtent ? logical.height - height : 0)
}

/// WinSDK's `GetWindowRect`, with a window larger than Windows allows at
/// its logical size, from the same top-left corner (#436).
@discardableResult
func GetWindowRect(_ hWnd: HWND?, _ lpRect: UnsafeMutablePointer<RECT>?) -> Bool {
    let result = WinSDK.GetWindowRect(hWnd, lpRect)
    if !win32OversizedWindows.isEmpty, let hwnd = hWnd, let rect = lpRect {
        let extra = oversize(hwnd, actual: rect.pointee)
        rect.pointee.right += extra.x
        rect.pointee.bottom += extra.y
    }
    return result
}

/// WinSDK's `GetClientRect`, with a window larger than Windows allows at
/// its logical size (#436).
@discardableResult
func GetClientRect(_ hWnd: HWND?, _ lpRect: UnsafeMutablePointer<RECT>?) -> Bool {
    let result = WinSDK.GetClientRect(hWnd, lpRect)
    if !win32OversizedWindows.isEmpty, let hwnd = hWnd, let rect = lpRect {
        var window = RECT()
        WinSDK.GetWindowRect(hwnd, &window)
        let extra = oversize(hwnd, actual: window)
        rect.pointee.right += extra.x
        rect.pointee.bottom += extra.y
    }
    return result
}

/// How many ScrollViews are in tall or wide mode (internal for tests). While
/// it is 0, a placement in 16-bit range takes WinSDK's path with no extra
/// work.
var win32TallScrollViewCount = 0

/// A position or shift on both axes.
struct Win32Offset: Equatable {
    var x: Int32
    var y: Int32
    static let zero = Win32Offset(x: 0, y: 0)
    static func + (a: Win32Offset, b: Win32Offset) -> Win32Offset { Win32Offset(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: Win32Offset, b: Win32Offset) -> Win32Offset { Win32Offset(x: a.x - b.x, y: a.y - b.y) }
}

/// Where a tall or wide ScrollView's content windows are: kept on its
/// state, so it goes away with it.
final class Win32TallTable {
    struct Placement {
        /// The position layout gave the window in its parent.
        var logical: Win32Offset
        /// The position it was placed at (after any shift and Windows'
        /// clamp). On an axis where the window is no longer there, it was
        /// moved by a plain placement, and its actual position is its
        /// logical one.
        var placed: Win32Offset
        /// Its shift as a large container (0 for others).
        var shift: Win32Offset = .zero
    }

    private(set) var placements: [HWND: Placement] = [:]
    /// The children of a container longer than `win32TallBound` on a large
    /// axis, by container: the only ones a scroll can move without a shift
    /// change. Dropped when any child of the container is placed.
    var largeChildren: [HWND: [HWND]] = [:]
    private var pruneAt = 4096

    func placement(of hwnd: HWND) -> Placement? { placements[hwnd] }

    func record(_ hwnd: HWND, logical: Win32Offset, placed: Win32Offset, shift: Win32Offset? = nil) {
        let keptShift = shift ?? placements[hwnd]?.shift ?? .zero
        placements[hwnd] = Placement(logical: logical,
                                     placed: Win32Offset(x: win32Clamp16(placed.x), y: win32Clamp16(placed.y)),
                                     shift: keptShift)
        if placements.count > pruneAt {
            placements = placements.filter { IsWindow($0.key) }
            largeChildren = largeChildren.filter { IsWindow($0.key) }
            pruneAt = max(4096, placements.count * 2)
        }
    }

    /// `hwnd`'s logical position, given its actual one in its parent.
    func logical(of hwnd: HWND, actual: Win32Offset) -> Win32Offset {
        guard let entry = placements[hwnd] else { return actual }
        return Win32Offset(x: entry.placed.x == actual.x ? entry.logical.x : actual.x,
                           y: entry.placed.y == actual.y ? entry.logical.y : actual.y)
    }

    func shift(of hwnd: HWND) -> Win32Offset { placements[hwnd]?.shift ?? .zero }
}

/// Where Windows puts a child asked to go to `v` on one axis.
func win32Clamp16(_ v: Int32) -> Int32 { min(max(v, -32768), 32767) }

/// Where `hwnd`'s client origin is on screen.
private func clientOrigin(_ hwnd: HWND) -> Win32Offset {
    var point = POINT(x: 0, y: 0)
    ClientToScreen(hwnd, &point)
    return Win32Offset(x: point.x, y: point.y)
}

private func origin(of rect: RECT) -> Win32Offset { Win32Offset(x: rect.left, y: rect.top) }

/// `hwnd`'s logical position in `content`'s client area (`content` being a
/// ScrollView's content window above it), or nil when `content` isn't above
/// it. Equals the on-screen offset except in tall or wide content, where it
/// is the position past 32,767 px that layout gave it.
func win32LogicalOffset(of hwnd: HWND, in content: HWND, state: ScrollViewState) -> Win32Offset? {
    var offset = Win32Offset.zero
    var window = hwnd
    while window != content {
        guard let parent = GetParent(window) else { return nil }
        var rect = RECT()
        GetWindowRect(window, &rect)
        offset = offset + state.tallTable.logical(of: window, actual: origin(of: rect) - clientOrigin(parent))
        window = parent
    }
    return offset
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

/// The shift a window gets on one axis at logical leading edge `lead` (in
/// the ScrollView's client area) with length `length`: none unless it is a
/// container longer than `win32TallBound` whose leading edge is more than
/// that far before the visible area.
private func largeShift(lead: Int32, length: Int32, isContainer: Bool) -> Int32 {
    guard isContainer, length > win32TallBound, lead < -win32TallBound else { return 0 }
    let needed = -win32TallBound - lead
    return (needed + win32TallQuantum - 1) / win32TallQuantum * win32TallQuantum
}

private func hasChildWindows(_ hwnd: HWND) -> Bool {
    GetWindow(hwnd, UINT(GW_CHILD)) != nil && !isScrollViewWindow(hwnd)
}

/// Whether a window of this size is long on an axis the ScrollView is large
/// on: only those can need a shift.
private func isLarge(width: Int32, height: Int32, state: ScrollViewState) -> Bool {
    (state.isTall && height > win32TallBound) || (state.isWide && width > win32TallBound)
}

/// A window's shift at logical position `lead` (in the ScrollView's client
/// area) with this size.
private func largeShift(lead: Win32Offset, width: Int32, height: Int32, isContainer: Bool,
                        state: ScrollViewState) -> Win32Offset {
    Win32Offset(x: state.isWide ? largeShift(lead: lead.x, length: width, isContainer: isContainer) : 0,
                y: state.isTall ? largeShift(lead: lead.y, length: height, isContainer: isContainer) : 0)
}

/// Clip `hwnd` to its logical extent: a window shifted by `shift` reaches
/// that far past its logical trailing edges.
private func applyRegion(_ hwnd: HWND, _ shift: Win32Offset, old: Win32Offset,
                         width: Int32, height: Int32, sizeChanged: Bool) {
    if shift != .zero, shift != old || sizeChanged {
        SetWindowRgn(hwnd, CreateRectRgn(0, 0, max(0, width - shift.x), max(0, height - shift.y)), true)
    } else if shift == .zero, old != .zero {
        SetWindowRgn(hwnd, nil, true)
    }
}

/// Re-place `parent`'s children after it moved or its shift changed.
/// `trueLead` and `actualLead` are `parent`'s logical and actual origin in
/// the ScrollView's client area. With an unchanged shift only large
/// children can need a new place (their own shift follows their position),
/// and those are cached per container, so a scroll step doesn't query every
/// row; after a shift change every child moves by it, in one deferred batch.
private func updateLargeChildren(of parent: HWND, trueLead: Win32Offset, actualLead: Win32Offset,
                                 shiftChanged: Bool, state: ScrollViewState) {
    let table = state.tallTable
    let parentOrigin = clientOrigin(parent)
    let candidates: [HWND]
    var collectsLarge = false
    if !shiftChanged, let cached = table.largeChildren[parent],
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
        collectsLarge = true
    }

    var largeKids: [HWND] = []
    var batch: [(hwnd: HWND, at: Win32Offset)] = []
    for child in candidates {
        var rect = RECT()
        GetWindowRect(child, &rect)
        let width = rect.right - rect.left, height = rect.bottom - rect.top
        let large = isLarge(width: width, height: height, state: state)
        if large { largeKids.append(child) }
        guard shiftChanged || large else { continue }
        let actualRel = origin(of: rect) - parentOrigin
        let logical = table.logical(of: child, actual: actualRel)
        let lead = trueLead + logical
        let old = table.shift(of: child)
        let shift = largeShift(lead: lead, width: width, height: height,
                               isContainer: large && hasChildWindows(child), state: state)
        let actual = lead + shift
        let rel = actual - actualLead
        // Before the move: layout run by it places the grandchildren with
        // the new shift.
        table.record(child, logical: logical, placed: rel, shift: shift)
        applyRegion(child, shift, old: old, width: width, height: height, sizeChanged: false)
        if large || shift != old {
            // Its children are placed from where it is: move it now.
            if rel != actualRel {
                WinSDK.SetWindowPos(child, nil, rel.x, rel.y, 0, 0,
                                    UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE))
            }
            updateLargeChildren(of: child, trueLead: lead, actualLead: actual,
                                shiftChanged: shift != old, state: state)
        } else if rel != actualRel {
            batch.append((child, rel))
        }
    }
    if collectsLarge { table.largeChildren[parent] = largeKids }
    guard !batch.isEmpty else { return }
    let flags = UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE)
    var hdwp = BeginDeferWindowPos(Int32(batch.count))
    for move in batch {
        guard let pending = hdwp else { break }
        hdwp = WinSDK.DeferWindowPos(pending, move.hwnd, nil, move.at.x, move.at.y, 0, 0, flags)
    }
    if let hdwp, EndDeferWindowPos(hdwp) { return }
    // A batch can fail (out of memory): place them one by one.
    for move in batch {
        WinSDK.SetWindowPos(move.hwnd, nil, move.at.x, move.at.y, 0, 0, flags)
    }
}

/// Every window placement in this module: WinSDK's `SetWindowPos`, keeping
/// logical positions apart from actual ones in tall or wide ScrollView
/// content (#292, #435). See the top of this file.
@discardableResult
func SetWindowPos(_ hWnd: HWND?, _ hWndInsertAfter: HWND?, _ X: Int32, _ Y: Int32,
                  _ cx: Int32, _ cy: Int32, _ uFlags: UINT) -> Bool {
    let moves = uFlags & UINT(SWP_NOMOVE) == 0
    let outOfRange = moves && (X != win32Clamp16(X) || Y != win32Clamp16(Y))
    let resizes = uFlags & UINT(SWP_NOSIZE) == 0
    guard win32TallScrollViewCount > 0 || outOfRange,
          let hwnd = hWnd, GetWindowLongW(hwnd, GWL_STYLE) & LONG(WS_CHILD) != 0,
          let parent = GetParent(hwnd), let (scrollView, state) = enclosingScrollView(from: parent) else {
        // Before the resize: layout run by it reads the logical size.
        if resizes, let hwnd = hWnd { recordSize(hwnd, cx, cy) }
        return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
    }
    let table = state.tallTable
    let requested = Win32Offset(x: X, y: Y)
    guard state.isTall || state.isWide else {
        // Not tall or wide yet: content is laid out before its ScrollView
        // knows its size. Keep where layout put a window Windows will clamp.
        if outOfRange { table.record(hwnd, logical: requested, placed: requested) }
        if resizes { recordSize(hwnd, cx, cy) }
        return WinSDK.SetWindowPos(hWnd, hWndInsertAfter, X, Y, cx, cy, uFlags)
    }
    table.largeChildren[parent] = nil

    // The parent's logical and actual origin in the ScrollView's client area.
    let parentOrigin = clientOrigin(parent)
    let actualParentLead = parentOrigin - clientOrigin(scrollView)
    let trueParentLead = actualParentLead - table.shift(of: parent)

    // Its size before this call, logical: read before the new one is kept.
    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    if resizes { recordSize(hwnd, cx, cy) }
    let width = resizes ? cx : rect.right - rect.left
    let height = resizes ? cy : rect.bottom - rect.top
    let logical = moves ? requested : table.logical(of: hwnd, actual: origin(of: rect) - parentOrigin)
    let lead = trueParentLead + logical
    let old = table.shift(of: hwnd)
    let large = isLarge(width: width, height: height, state: state)
    let shift = largeShift(lead: lead, width: width, height: height,
                           isContainer: large && hasChildWindows(hwnd), state: state)
    let actual = lead + shift
    let rel = actual - actualParentLead
    let sizeChanged = resizes && (width != rect.right - rect.left || height != rect.bottom - rect.top)
    // Before the move: layout run by it places the children with the new
    // shift.
    table.record(hwnd, logical: logical, placed: rel, shift: shift)
    applyRegion(hwnd, shift, old: old, width: width, height: height, sizeChanged: sizeChanged)

    var flags = uFlags
    if !moves, shift != old {
        // Only resized, but its shift moves it.
        flags &= ~UINT(SWP_NOMOVE)
    }
    let result = WinSDK.SetWindowPos(hwnd, hWndInsertAfter, rel.x, rel.y, cx, cy, flags)
    if large || shift != old {
        updateLargeChildren(of: hwnd, trueLead: lead, actualLead: actual, shiftChanged: shift != old, state: state)
    }
    return result
}

/// `DeferWindowPos` for the rows of a lazy stack or grid: in tall or wide
/// content, placed as `SetWindowPos` places a window that isn't a large
/// container.
func DeferWindowPos(_ hWinPosInfo: HDWP?, _ hWnd: HWND?, _ hWndInsertAfter: HWND?,
                    _ x: Int32, _ y: Int32, _ cx: Int32, _ cy: Int32, _ uFlags: UINT) -> HDWP? {
    let moves = uFlags & UINT(SWP_NOMOVE) == 0
    let outOfRange = moves && (x != win32Clamp16(x) || y != win32Clamp16(y))
    if uFlags & UINT(SWP_NOSIZE) == 0, let hwnd = hWnd { recordSize(hwnd, cx, cy) }
    guard win32TallScrollViewCount > 0 || outOfRange, moves,
          let hwnd = hWnd, let parent = GetParent(hwnd),
          let (_, state) = enclosingScrollView(from: parent) else {
        return WinSDK.DeferWindowPos(hWinPosInfo, hWnd, hWndInsertAfter, x, y, cx, cy, uFlags)
    }
    let table = state.tallTable
    let requested = Win32Offset(x: x, y: y)
    let large = state.isTall || state.isWide
    let placed = large ? requested - table.shift(of: parent) : requested
    if large || outOfRange {
        if large { table.largeChildren[parent] = nil }
        table.record(hwnd, logical: requested, placed: placed)
    }
    return WinSDK.DeferWindowPos(hWinPosInfo, hWnd, hWndInsertAfter, placed.x, placed.y, cx, cy, uFlags)
}
