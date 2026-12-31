import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - Lazy grids (#296)
//
// LazyVGrid / LazyHGrid lay out as SwiftUI's do. The GridItems make tracks
// across the grid (LazyVGrid's columns, LazyHGrid's rows), and the cells
// fill them in order, a line at a time (a row of a LazyVGrid, a column of a
// LazyHGrid). A line is as long as its longest cell along it, and the
// grid's `spacing` separates lines.
//
// The grid fills the space across its tracks it's given (a LazyVGrid takes
// the width), so its tracks follow the window's size: it lays them out on
// WM_SIZE, and when that changes its height (its width, for a LazyHGrid) it
// tells the layouts above it (winPropagateNaturalSize).
//
// A LazyVGrid in a vertical ScrollView is virtualized, a line of cells at a
// time (Win32LazyStack.swift, #287). Elsewhere, and a LazyHGrid always,
// every cell is built, each at its item's path, so a cell keeps its @State
// across rebuilds.

/// One track across a lazy grid: where it starts and how long it is, in px,
/// and how its cells are aligned in it.
struct Win32GridTrack: Equatable {
    var offset: Int32
    var length: Int32
    var alignment: Alignment?
}

/// The tracks `items` make across `available` px, as SwiftUI's lazy grids
/// do. `px` converts points to px. With `available` nil, the natural
/// tracks: a flexible item as long as `natural` (the longest cell),
/// clamped to its range, and an adaptive item one such track.
///
/// - `.fixed(l)`: exactly `l`.
/// - `.flexible(min, max)`: an equal share of what the fixed items and the
///   spacing leave, clamped to its range.
/// - `.adaptive(min, max)`: a share like a flexible item's (at least
///   `min`), split into as many tracks of at least `min` as fit, each at
///   most `max`, its spacing between them.
///
/// An item's `spacing` (8 points when nil) follows it. Tracks shorter than
/// `available` in all are centered in it.
func win32GridTracks(_ items: [GridItem], available: Int32?, natural: Int32 = 0,
                     px: (Double) -> Int32) -> [Win32GridTrack] {
    let items = items.isEmpty ? [GridItem()] : items
    let defaultSpacing = px(Double(resolveStackSpacing(stackDefaultSpacing)))
    let spacings = items.map { $0.spacing.map(px) ?? defaultSpacing }
    func length(_ value: Double) -> Int32 { value.isFinite ? px(value) : Int32.max }
    // An item's range for its share.
    let bounds: [(min: Int32, max: Int32)?] = items.map {
        switch $0.size {
        case .fixed: return nil
        case .flexible(let mn, let mx): return (px(mn), max(px(mn), length(mx)))
        case .adaptive(let mn, _): return (px(mn), Int32.max)
        }
    }

    // Each item's share.
    var shares = [Int32](repeating: 0, count: items.count)
    for (i, item) in items.enumerated() {
        if case .fixed(let l) = item.size { shares[i] = px(l) }
    }
    if let available {
        var free = available - spacings.dropLast().reduce(0, +) - shares.reduce(0, +)
        var open = items.indices.filter { bounds[$0] != nil }
        while !open.isEmpty {
            let share = max(free, 0) / Int32(open.count)
            let clamped = open.filter { share < bounds[$0]!.min || share > bounds[$0]!.max }
            if clamped.isEmpty {
                var remainder = max(free, 0) - share * Int32(open.count)
                for i in open {
                    shares[i] = share + (remainder > 0 ? 1 : 0)
                    remainder -= 1
                }
                break
            }
            for i in clamped {
                shares[i] = min(max(share, bounds[i]!.min), bounds[i]!.max)
                free -= shares[i]
            }
            open.removeAll { clamped.contains($0) }
        }
    } else {
        for i in items.indices {
            if let range = bounds[i] { shares[i] = min(max(natural, range.min), range.max) }
        }
    }

    var tracks: [Win32GridTrack] = []
    var position: Int32 = 0
    for (i, item) in items.enumerated() {
        if case .adaptive(let mn, let mx) = item.size, available != nil {
            let minimum = max(px(mn), 1), spacing = spacings[i]
            let count = max(1, (shares[i] + spacing) / (minimum + spacing))
            let each = min((shares[i] - spacing * (count - 1)) / count, length(mx))
            for k in 0..<count {
                tracks.append(Win32GridTrack(offset: position, length: max(each, 0), alignment: item.alignment))
                position += max(each, 0) + (k < count - 1 ? spacing : 0)
            }
        } else {
            tracks.append(Win32GridTrack(offset: position, length: shares[i], alignment: item.alignment))
            position += shares[i]
        }
        if i < items.count - 1 { position += spacings[i] }
    }
    if let available, position < available {
        let start = (available - position) / 2
        for i in tracks.indices { tracks[i].offset += start }
    }
    return tracks
}

/// Where a cell goes in its slot, along x and y: 0 at the start, 1 at the
/// end.
func win32AlignmentFractions(_ alignment: Alignment) -> (x: Int32, y: Int32) {
    switch alignment {
    case .topLeading: return (0, 0)
    case .top: return (1, 0)
    case .topTrailing: return (2, 0)
    case .leading: return (0, 1)
    case .center: return (1, 1)
    case .trailing: return (2, 1)
    case .bottomLeading: return (0, 2)
    case .bottom: return (1, 2)
    case .bottomTrailing: return (2, 2)
    }
}

/// A lazy grid's window state.
final class Win32LazyGridState {
    let hwnd: HWND
    /// The axis the tracks are laid across: horizontal for a LazyVGrid
    /// (columns side by side), vertical for a LazyHGrid.
    let trackAxis: Axis
    let gridItems: [GridItem]
    /// A cell's alignment when its GridItem has none.
    let defaultAlignment: Alignment
    /// The space between lines, in px.
    let lineSpacing: Int32
    private let px: (Double) -> Int32
    private(set) var cells: [HWND] = []
    private var cellSizes: [WinSize] = []
    /// Where each cell sits when the grid has sections; nil otherwise.
    private var placements: [Win32LazyRowPlacement]?
    /// What the grid reports to the layouts above it: its natural extent
    /// across the tracks, and its lines' at its current size.
    private(set) var naturalSize = WinSize(width: 0, height: 0)
    /// A natural-size report is posted (lazyGridReportMessage).
    private var reportPosted = false

    init(hwnd: HWND, trackAxis: Axis, gridItems: [GridItem], defaultAlignment: Alignment,
         lineSpacing: Int32, px: @escaping (Double) -> Int32) {
        self.hwnd = hwnd
        self.trackAxis = trackAxis
        self.gridItems = gridItems
        self.defaultAlignment = defaultAlignment
        self.lineSpacing = lineSpacing
        self.px = px
    }

    fileprivate func add(_ cell: HWND, placement: Win32LazyRowPlacement?) {
        cells.append(cell)
        cellSizes.append(windowSize(of: cell))
        if let placement {
            if placements == nil { placements = [] }
            placements!.append(placement)
        }
    }

    /// A section's header or footer: across every track.
    private func spansLine(_ k: Int) -> Bool {
        guard let placements, k < placements.count else { return false }
        return placements[k].spansLine
    }

    /// A size's extent across the tracks and along the lines.
    private func across(_ size: WinSize) -> Int32 { trackAxis == .horizontal ? size.width : size.height }
    private func along(_ size: WinSize) -> Int32 { trackAxis == .horizontal ? size.height : size.width }

    private var clientSize: WinSize {
        var r = RECT()
        GetClientRect(hwnd, &r)
        return WinSize(width: r.right - r.left, height: r.bottom - r.top)
    }

    /// The tracks, each line's extent, and the natural size, laid out
    /// across `available` px (nil: the natural tracks).
    private func measure(available: Int32?)
        -> (tracks: [Win32GridTrack], lines: [Int32], table: Win32LazyLineTable, natural: WinSize) {
        let longest = cellSizes.indices.filter { !spansLine($0) }.map { across(cellSizes[$0]) }.max() ?? 0
        let naturalTracks = win32GridTracks(gridItems, available: nil, natural: longest, px: px)
        let naturalAcross = naturalTracks.last.map { $0.offset + $0.length } ?? 0
        let tracks = available.map { win32GridTracks(gridItems, available: $0, natural: longest, px: px) }
            ?? naturalTracks
        let table = Win32LazyLineTable(perLine: max(tracks.count, 1), itemCount: cellSizes.count,
                                       placements: placements)
        var lines = [Int32](repeating: 0, count: table.count)
        for (k, size) in cellSizes.enumerated() {
            lines[table.line(of: k)] = max(lines[table.line(of: k)], along(size))
        }
        let alongTotal = lines.reduce(0, +) + lineSpacing * Int32(max(lines.count - 1, 0))
        let natural = trackAxis == .horizontal
            ? WinSize(width: naturalAcross, height: alongTotal)
            : WinSize(width: alongTotal, height: naturalAcross)
        return (tracks, lines, table, natural)
    }

    /// The size the grid takes before its parent sizes it.
    fileprivate func initialSize() -> WinSize {
        naturalSize = measure(available: nil).natural
        return naturalSize
    }

    /// Lay the cells out in the grid's current size; tell the layouts above
    /// when that changes the grid's natural size.
    ///
    /// That report waits for the current layout to finish: a WM_SIZE comes
    /// from the parent's layout, which would place the views after the grid
    /// at their old positions after the report laid them out again.
    func layout() {
        let available = across(clientSize)
        let (tracks, lines, table, natural) = measure(available: available > 0 ? available : nil)
        let perLine = max(tracks.count, 1)
        let spanning = Win32GridTrack(offset: 0, length: available > 0 ? available : across(natural),
                                      alignment: nil)
        var lineStart = [Int32](repeating: 0, count: lines.count)
        for i in lines.indices.dropFirst() { lineStart[i] = lineStart[i - 1] + lines[i - 1] + lineSpacing }

        var frames: [(hwnd: HWND, x: Int32, y: Int32, width: Int32, height: Int32)] = []
        for (k, cell) in cells.enumerated() {
            let line = table.line(of: k)
            let track = spansLine(k) ? spanning : tracks[(k - table.range(of: line).lowerBound) % perLine]
            let alignment = win32AlignmentFractions(track.alignment ?? defaultAlignment)
            let fillsAcross = trackAxis == .horizontal ? shouldExpandWidth(cell) : shouldExpandHeight(cell)
            let fillsAlong = trackAxis == .horizontal ? shouldExpandHeight(cell) : shouldExpandWidth(cell)
            let size = cellSizes[k]
            let a = fillsAcross ? track.length : min(across(size), track.length)
            let b = fillsAlong ? lines[line] : min(along(size), lines[line])
            let fractionAcross = trackAxis == .horizontal ? alignment.x : alignment.y
            let fractionAlong = trackAxis == .horizontal ? alignment.y : alignment.x
            let offsetAcross = track.offset + (track.length - a) * fractionAcross / 2
            let offsetAlong = lineStart[line] + (lines[line] - b) * fractionAlong / 2
            frames.append(trackAxis == .horizontal
                ? (cell, offsetAcross, offsetAlong, a, b)
                : (cell, offsetAlong, offsetAcross, b, a))
        }
        let flags = UINT(SWP_NOZORDER | SWP_NOACTIVATE)
        var batch = BeginDeferWindowPos(Int32(frames.count))
        for f in frames {
            guard let pending = batch else { break }
            batch = DeferWindowPos(pending, f.hwnd, nil, f.x, f.y, f.width, f.height, flags)
        }
        if let batch, EndDeferWindowPos(batch) {
            // Moved in one batch.
        } else {
            for f in frames { SetWindowPos(f.hwnd, nil, f.x, f.y, f.width, f.height, flags) }
        }

        if natural != naturalSize, !reportPosted {
            reportPosted = true
            PostMessageW(hwnd, lazyGridReportMessage, 0, 0)
        }
    }

    /// Tell the layouts above the grid its natural size, if it changed.
    fileprivate func reportNaturalSize() {
        reportPosted = false
        let available = across(clientSize)
        let natural = measure(available: available > 0 ? available : nil).natural
        guard natural != naturalSize else { return }
        naturalSize = natural
        winPropagateNaturalSize(of: hwnd, to: natural)
    }

    /// A cell's natural size changed (its host rebuilt); returns the grid's
    /// new natural size at its current size.
    func cellNaturalSizeChanged(_ cell: HWND, to natural: WinSize) -> WinSize {
        if let k = cells.firstIndex(of: cell) { cellSizes[k] = natural }
        let available = across(clientSize)
        naturalSize = measure(available: available > 0 ? available : nil).natural
        return naturalSize
    }
}

// MARK: - Window

private let lazyGridSubclassID: UINT_PTR = 1
/// Posted to a grid whose natural size changed in a layout.
private let lazyGridReportMessage = UINT(WM_APP) + 0x22

private func lazyGridState(_ dwRefData: DWORD_PTR) -> Win32LazyGridState? {
    guard dwRefData != 0 else { return nil }
    return Unmanaged<Win32LazyGridState>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).takeUnretainedValue()
}

private let lazyGridProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        lazyGridState(dwRefData)?.layout()
        return 0

    case lazyGridReportMessage:
        lazyGridState(dwRefData)?.reportNaturalSize()
        return 0

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        return SendMessageW(findRootWindow(from: hwnd!), uMsg, wParam, lParam)

    case UINT(WM_HSCROLL), UINT(WM_VSCROLL):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            return SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<Win32LazyGridState>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).release()
        }
        RemoveWindowSubclass(hwnd, lazyGridProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// The lazy grid state of `hwnd`, if it is a lazy grid.
func winLazyGridState(of hwnd: HWND) -> Win32LazyGridState? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, lazyGridProc, lazyGridSubclassID, &ref) else { return nil }
    return lazyGridState(ref)
}

/// A lazy grid's window: every cell built, at its item's path, laid out in
/// the tracks `gridItems` make across `trackAxis`.
func winCreateLazyGrid<Data, Content: View>(
    items: [Data], contentBuilder: (Data) -> Content, gridItems: [GridItem],
    trackAxis: Axis, defaultAlignment: Alignment, spacing: Int, in context: RenderContext
) -> HWND? {
    registerStackClassIfNeeded(hInstance: context.hInstance)
    let hwnd = CreateWindowExW(
        0, stackContainerClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
        0, 0, 0, 0,
        context.parent, nil, context.hInstance, nil
    )!
    let parent = context.parent
    let state = Win32LazyGridState(
        hwnd: hwnd, trackAxis: trackAxis, gridItems: gridItems, defaultAlignment: defaultAlignment,
        lineSpacing: px(Double(resolveStackSpacing(spacing)), for: parent),
        px: { px($0, for: parent) })

    let cellContext = RenderContext(parent: hwnd, hInstance: context.hInstance)
    let (placements, paths) = win32TrackOwnReads { (win32LazyRowPlacements(items), win32LazyRowPaths(items)) }
    for (index, (item, path)) in zip(items, paths).enumerated() {
        // The content closure is the host's code; the cell renders outside it.
        let view = win32TrackOwnReads { contentBuilder(item) }
        let cell = path.components.count == 1
            ? withViewPathComponent(path.components[0]) { winRenderView(view, in: cellContext) }
            : winRenderView(view, in: cellContext)
        if let cell { state.add(cell, placement: placements?[index]) }
    }

    let size = state.initialSize()
    SetWindowPos(hwnd, nil, 0, 0, size.width, size.height, UINT(SWP_NOZORDER | SWP_NOMOVE))
    let statePtr = Unmanaged.passRetained(state).toOpaque()
    SetWindowSubclass(hwnd, lazyGridProc, lazyGridSubclassID, DWORD_PTR(UInt(bitPattern: statePtr)))
    state.layout()
    // The tracks fill the space across them the grid is given.
    if trackAxis == .horizontal { markExpandWidth(hwnd) } else { markExpandHeight(hwnd) }
    return hwnd
}

/// A grid's default cell alignment: `horizontal`, centered vertically.
func win32GridAlignment(_ horizontal: HorizontalAlignment) -> Alignment {
    switch horizontal {
    case .leading: return .leading
    case .trailing: return .trailing
    default: return .center
    }
}

/// A grid's default cell alignment: `vertical`, centered horizontally.
func win32GridAlignment(_ vertical: VerticalAlignment) -> Alignment {
    switch vertical {
    case .top: return .top
    case .bottom: return .bottom
    default: return .center
    }
}
