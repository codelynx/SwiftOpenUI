import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - One layout per full rebuild
//
// A container lays its children out on WM_SIZE. A full rebuild builds the
// tree bottom-up, and each container is placed by every container around it
// as those are built and sized: a window 15 levels down was laid out up to
// 15 times (1553 placements for 229 windows in Color Studio). While a
// rebuild builds its tree, a layout container only notes that it needs a
// layout; when the tree is built, each noted container is laid out once,
// from the top. A container's own size is still set as it's built, so a
// parent still reads its children's natural sizes while it's built.
//
// Lifted layers follow their placeholders the same way: a sync asked for
// while the tree is built is done once, at the end.

/// Whether a full rebuild holds back layout while it builds; tests turn it
/// off to compare the windows' rectangles with and without it.
var win32HoldsLayoutDuringRebuild = true

private var layoutHoldDepth = 0
private var heldLayouts: Set<HWND> = []
private var heldLiftSyncs: Set<HWND> = []

/// True while a rebuild builds its tree: layout containers wait.
var win32LayoutIsHeld: Bool { layoutHoldDepth > 0 }

/// Runs `build` with layout held back (see above), when it's on.
func win32HoldingLayout<T>(_ build: () -> T) -> T {
    guard win32HoldsLayoutDuringRebuild else { return build() }
    layoutHoldDepth += 1
    defer { layoutHoldDepth -= 1 }
    return build()
}

/// For a layout container's WM_SIZE: true while layout is held, and the
/// container is noted to be laid out later; false when it lays out now.
func win32DefersLayout(_ hwnd: HWND?) -> Bool {
    guard let hwnd else { return false }
    if layoutHoldDepth > 0 {
        heldLayouts.insert(hwnd)
        return true
    }
    if !heldLayouts.isEmpty { heldLayouts.remove(hwnd) }
    return false
}

/// For a lifted layer's sync: true while layout is held, and the window
/// whose move asked for it (a placeholder or an ancestor of one) is noted.
func win32DefersLiftSync(under hwnd: HWND) -> Bool {
    guard layoutHoldDepth > 0 else { return false }
    heldLiftSyncs.insert(hwnd)
    return true
}

/// After a rebuild's tree is built and its root placed: lays out, once and
/// from the top, each container that waited, then syncs the lifted layers
/// that waited. A container laid out by its parent meanwhile is done.
func win32LayOutHeldContainers() {
    guard layoutHoldDepth == 0 else { return }
    if !heldLayouts.isEmpty {
        let waiting = heldLayouts.filter { IsWindow($0) }
            .map { (hwnd: $0, depth: windowDepth($0)) }
            .sorted { $0.depth < $1.depth }
        win32MeasuringOnce {
            for entry in waiting where heldLayouts.contains(entry.hwnd) {
                heldLayouts.remove(entry.hwnd)
                guard IsWindow(entry.hwnd) else { continue }
                var r = RECT()
                GetClientRect(entry.hwnd, &r)
                let size = (UInt(UInt16(truncatingIfNeeded: r.bottom)) << 16)
                    | UInt(UInt16(truncatingIfNeeded: r.right))
                SendMessageW(entry.hwnd, UINT(WM_SIZE), WPARAM(SIZE_RESTORED), LPARAM(Int(bitPattern: size)))
            }
        }
        heldLayouts.removeAll()
    }
    if !heldLiftSyncs.isEmpty {
        let movers = heldLiftSyncs.filter { IsWindow($0) }
        heldLiftSyncs.removeAll()
        win32SyncLiftedLayers(underAnyOf: movers)
    }
}

private func windowDepth(_ hwnd: HWND) -> Int {
    var depth = 0
    var current = GetParent(hwnd)
    while let c = current {
        depth += 1
        current = GetParent(c)
    }
    return depth
}

// MARK: - Measuring each window once per layout pass
//
// A stack asks each child how tall it is at the width it gets, and a
// container child asks its own children: every layout of a container
// measures its whole subtree again, so a window deep in the tree is
// measured once per container around it. During one layout pass the
// answers don't change (natural sizes are fixed until
// `winPropagateNaturalSize` records new ones, which forgets them), so each
// is measured once.

private struct MeasureKey: Hashable {
    let hwnd: Int
    let width: Int32
    let naturalWidth: Int32
    let naturalHeight: Int32
}

private var measureScopeDepth = 0
private var measuredHeights: [MeasureKey: Int32] = [:]

/// Runs `work` (a layout pass) measuring each window once for each width.
func win32MeasuringOnce<T>(_ work: () -> T) -> T {
    measureScopeDepth += 1
    defer {
        measureScopeDepth -= 1
        if measureScopeDepth == 0 { measuredHeights.removeAll(keepingCapacity: true) }
    }
    return work()
}

/// `measure()`'s answer, remembered for the layout pass running now.
func win32MeasuredOnce(_ hwnd: HWND, _ width: Int32, _ natural: Win32NaturalPair,
                       _ measure: () -> Int32) -> Int32 {
    guard measureScopeDepth > 0 else { return measure() }
    let key = MeasureKey(hwnd: Int(bitPattern: hwnd), width: width,
                         naturalWidth: natural.width, naturalHeight: natural.height)
    if let height = measuredHeights[key] { return height }
    let height = measure()
    measuredHeights[key] = height
    return height
}

/// A natural size changed: what was measured may not hold any more.
func win32ForgetMeasurements() {
    if !measuredHeights.isEmpty { measuredHeights.removeAll(keepingCapacity: true) }
}

/// Notes `hwnd` to be laid out (sent WM_SIZE) when the held layout runs:
/// for work a container does at its final size only.
func win32LayOutLater(_ hwnd: HWND) {
    heldLayouts.insert(hwnd)
}
