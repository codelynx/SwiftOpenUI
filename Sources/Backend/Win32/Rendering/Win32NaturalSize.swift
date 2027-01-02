import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - Natural-size propagation (#71)
//
// Win32 has no measure pass: a container measures its children once, from
// their window rects at creation, and keeps those sizes (e.g.
// `StackLayoutInfo.naturalSizes`). When a child's natural size changes later,
// by an in-place text update or a child host's own rebuild, nothing told the
// containers above it, so they kept the old geometry: text was clipped and
// its neighbours didn't move.
//
// `winPropagateNaturalSize` walks up from the changed HWND. Each container
// that knows how it sizes itself records the child's new natural size and
// reports its own. The walk stops at the first container whose natural size
// didn't change, or below a parent that doesn't take part (a window, a grid
// row, ...); that topmost node keeps its current size. A ScrollView takes
// part but keeps its own size: its content's new height becomes its scroll
// range.
// Then the path is laid out again from the top down. Every container here
// lays its children out on WM_SIZE, so "lay out again" is a WM_SIZE at the
// container's current size.

/// How a container's natural size follows its children's.
private enum Win32NaturalSizer {
    case stack(StackLayoutInfo)
    case zStack(ZStackLayoutInfo)
    case padding(PaddingLayoutInfo)
    case frame(FrameLayoutInfo)
    /// Fills its child into its client rect minus fixed insets
    /// (foregroundColor, background, border), or centers it in a box of the
    /// child's size (a custom-label button).
    case wrapper
    case host(Win32ViewHost)
    /// A lazy stack (#287): its height is its rows'.
    case lazyStack(Win32LazyStackState)
    /// A lazy grid (#296): its lines' extent follows its cells'.
    case lazyGrid(Win32LazyGridState)
    /// A ScrollView keeps its own size; its content takes the new size,
    /// and the scroll range follows (#287).
    case scrollView(ScrollViewState)
    /// A Grid: a cell's column and row follow it (#669).
    case grid(Win32GridLayoutInfo)
    /// A Picker's label and control: the control follows the label (#669).
    case labeledRow(Win32LabeledRowInfo)

    init?(container: HWND) {
        var ref: DWORD_PTR = 0
        if GetWindowSubclass(container, stackLayoutProc, 1, &ref), ref != 0 {
            let info = Unmanaged<StackLayoutInfo>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
            guard info.tracksNaturalSize else { return nil }
            self = .stack(info)
        } else if GetWindowSubclass(container, zStackLayoutProc, 1, &ref), ref != 0 {
            self = .zStack(Unmanaged<ZStackLayoutInfo>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue())
        } else if GetWindowSubclass(container, paddingLayoutProc, 2, &ref), ref != 0 {
            self = .padding(Unmanaged<PaddingLayoutInfo>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue())
        } else if GetWindowSubclass(container, frameLayoutProc, 3, &ref), ref != 0 {
            self = .frame(Unmanaged<FrameLayoutInfo>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue())
        } else if let host = win32ViewHost(ofContainer: container) {
            self = .host(host)
        } else if let lazy = winLazyStackState(of: container) {
            self = .lazyStack(lazy)
        } else if let grid = winLazyGridState(of: container) {
            self = .lazyGrid(grid)
        } else if let scroll = winScrollViewState(of: container), scroll.child != nil {
            self = .scrollView(scroll)
        } else if let grid = win32GridLayoutInfo(of: container) {
            self = .grid(grid)
        } else if let row = win32LabeledRowInfo(of: container) {
            self = .labeledRow(row)
        } else {
            switch hostedNodeKind(of: container) {
            case .foregroundColor, .background, .border, .button:
                // A custom-label button sizes to its label and centers it.
                self = .wrapper
            default:
                return nil
            }
        }
    }

    /// The container's natural size from its recorded children.
    func naturalSize(of container: HWND) -> WinSize {
        switch self {
        case .stack(let info):
            let size = stackNaturalSize(info: info, childSizes: info.naturalSizes)
            return WinSize(width: size.width, height: size.height)
        case .zStack(let info):
            return WinSize(width: info.naturalSizes.map(\.width).max() ?? 0,
                           height: info.naturalSizes.map(\.height).max() ?? 0)
        case .padding(let info):
            let child = info.childNaturalSize
            return WinSize(width: child.width + info.leading + info.trailing,
                           height: child.height + info.top + info.bottom)
        case .frame(let info):
            let result = computeFrameLayout(
                childNaturalSize: info.childNaturalSize,
                width: info.frameWidth, height: info.frameHeight,
                minWidth: info.frameMinWidth, minHeight: info.frameMinHeight,
                maxWidth: info.frameMaxWidth, maxHeight: info.frameMaxHeight,
                alignment: info.alignment,
                expandsToFillWidth: info.expandsToFillWidth,
                expandsToFillHeight: info.expandsToFillHeight
            )
            return WinSize(width: Int32(ceil(result.containerSize.width)),
                           height: Int32(ceil(result.containerSize.height)))
        case .wrapper:
            // A button with a view as its label is as big as its label's
            // natural size and its padding; it may lay the label out
            // narrower (#626).
            if let natural = win32CustomLabelButtonNatural(container) {
                return WinSize(width: natural.width, height: natural.height)
            }
            return windowSize(of: container)
        case .host(let host):
            return host.childNaturalSize ?? windowSize(of: container)
        case .lazyStack(let lazy):
            return lazy.naturalSize
        case .lazyGrid(let grid):
            return grid.naturalSize
        case .scrollView:
            return windowSize(of: container)
        case .grid(let grid):
            return grid.naturalSize
        case .labeledRow(let row):
            return row.naturalSize
        }
    }

    /// Record `child`'s new natural size; returns the container's new one.
    func record(child: HWND, natural: WinSize, in container: HWND) -> WinSize {
        switch self {
        case .stack(let info):
            if let i = info.children.firstIndex(of: child) {
                info.naturalSizes[i] = (width: natural.width, height: natural.height)
            }
        case .zStack(let info):
            if let i = info.children.firstIndex(of: child) {
                info.naturalSizes[i] = (width: natural.width, height: natural.height)
            }
        case .padding(let info):
            info.childNaturalSize = natural
        case .frame(let info):
            info.childNaturalSize = natural.viewSize
        case .wrapper:
            if win32SetCustomLabelButtonChildNatural(container, (natural.width, natural.height)),
               let button = win32CustomLabelButtonNatural(container) {
                return WinSize(width: button.width, height: button.height)
            }
            // The insets around the child stay the same.
            let container = windowSize(of: container), old = windowSize(of: child)
            return WinSize(width: container.width + natural.width - old.width,
                           height: container.height + natural.height - old.height)
        case .host(let host):
            host.childNaturalSize = natural
        case .lazyStack(let lazy):
            lazy.rowNaturalSizeChanged(child, to: natural)
        case .lazyGrid(let grid):
            return grid.cellNaturalSizeChanged(child, to: natural)
        case .grid(let grid):
            return grid.cellNaturalSizeChanged(child, to: natural)
        case .labeledRow(let row):
            if child == row.label { row.labelNatural = natural }
        case .scrollView(let scroll):
            if child == scroll.child {
                scroll.contentWidth = natural.width
                scroll.contentHeight = natural.height
                scroll.naturalContentHeight = natural.height
                scroll.updateTallMode()
            }
        }
        return naturalSize(of: container)
    }
}

func windowSize(of hwnd: HWND) -> WinSize {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return WinSize(width: r.right - r.left, height: r.bottom - r.top)
}

/// Whether a node expands on each axis, and up to which caps.
struct Win32Expansion: Equatable {
    var width: Bool, height: Bool
    var maxWidth: Int32?, maxHeight: Int32?

    init(of hwnd: HWND) {
        width = shouldExpandWidth(hwnd)
        height = shouldExpandHeight(hwnd)
        maxWidth = expandMaxWidth(hwnd)
        maxHeight = expandMaxHeight(hwnd)
    }
}

/// A rebuild changed whether `node` (a host's container) expands. The hosts
/// that only wrap it take its flags, and if that reaches a WindowGroup or
/// Window window's root content, the window places it again. (A stack reads
/// its children's flags each time it lays out; this doesn't lay one out.)
func winPropagateExpansionChange(of node: HWND) {
    var node = node
    while let parent = GetParent(node), let host = win32ViewHost(ofContainer: parent), host.wraps(node) {
        host.resyncExpandFlagsFromChild()
        node = parent
    }
    if let window = GetParent(node) {
        win32RootContentChanged(node, in: window, naturalSize: nil)
    }
}

/// Tell the layouts above `node` that its natural size is now `natural`, and
/// lay the affected path out again.
func winPropagateNaturalSize(of node: HWND, to natural: WinSize) {
    // path[i + 1] is the parent of path[i].
    var path: [(hwnd: HWND, natural: WinSize)] = [(node, natural)]
    while let parent = GetParent(path.last!.hwnd),
          let sizer = Win32NaturalSizer(container: parent) {
        let old = sizer.naturalSize(of: parent)
        let new = sizer.record(child: path.last!.hwnd, natural: path.last!.natural, in: parent)
        path.append((parent, new))
        if new == old { break }
    }
    // A window that takes its content's size (a popover) grows or shrinks
    // with it, instead of keeping its size.
    if let top = path.last, let window = GetParent(top.hwnd), winContentFittingInset(of: window) != nil {
        winFitWindow(window, toContent: top.hwnd, natural: top.natural)
        relayout(top.hwnd)
    } else if let top = path.last, let window = GetParent(top.hwnd) {
        // A WindowGroup or Window window centers its root content at its
        // natural size: place it again at the new one.
        win32RootContentChanged(top.hwnd, in: window, naturalSize: top.natural)
    }
    guard path.count > 1 else { return }

    // The topmost node keeps its size; size each node below it to its new
    // natural size (a ZStack reads that back), then let its parent place it.
    for i in stride(from: path.count - 1, through: 1, by: -1) {
        let child = path[i - 1]
        // A scroll view sizes its content itself. A node that fills its
        // parent's width (or height) keeps that width: its parent gives it
        // the same one back, and shrinking it to its natural width first
        // would lay out all of it twice, once at each width (every built
        // row of a lazy stack, on each scroll step).
        if winScrollViewState(of: path[i].hwnd) == nil {
            let current = windowSize(of: child.hwnd)
            let width = shouldExpandWidth(child.hwnd) ? max(current.width, child.natural.width) : child.natural.width
            let height = shouldExpandHeight(child.hwnd) ? max(current.height, child.natural.height) : child.natural.height
            SetWindowPos(child.hwnd, nil, 0, 0, width, height,
                         UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
        }
        relayout(path[i].hwnd)
    }
    InvalidateRect(path.last!.hwnd, nil, true)
}

/// Change what `root` built, then let its containers take the new sizes
/// (#654). `root` is built but not placed yet: a modifier (a `.font`, a
/// style) changes the windows its content built, after it built them, and
/// each window that got another size (a text in a larger font) is
/// propagated up to `root`, which takes its new natural size. Its parent
/// reads that when it places it.
func winChangeKeepingNaturalSizes(in root: HWND, _ change: () -> Void) {
    var before: [HWND: WinSize] = [:]
    func snapshot(_ hwnd: HWND) {
        before[hwnd] = windowSize(of: hwnd)
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            snapshot(c)
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }
    snapshot(root)
    change()
    // All of them first: laying out one's container sizes its siblings
    // back to the sizes it recorded.
    let changed = before.compactMap { hwnd, size -> (HWND, old: WinSize, new: WinSize)? in
        guard hwnd != root, IsWindow(hwnd) else { return nil }
        let now = windowSize(of: hwnd)
        return now == size ? nil : (hwnd, size, now)
    }
    guard !changed.isEmpty else { return }
    // Back to their old sizes while the containers record the new ones: a
    // wrapper (a color, a background) works out its size from its child's
    // window size (#654 review).
    for c in changed {
        SetWindowPos(c.0, nil, 0, 0, c.old.width, c.old.height, UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
    }
    propagateNaturalSizes(changed.map { ($0.0, $0.new) }, within: root)
}

/// `winPropagateNaturalSize` for several windows under `root`, which takes
/// its new natural size instead of keeping its size. Every change is
/// recorded first, then each container on the way is laid out once, from
/// the top: a thousand texts in a stack lay it out once, not a thousand
/// times (#654 review).
private func propagateNaturalSizes(_ changes: [(HWND, WinSize)], within root: HWND) {
    var natural: [HWND: WinSize] = [:]
    var parentOf: [HWND: HWND] = [:]
    for (leaf, size) in changes {
        var node = leaf, value = size
        natural[node] = value
        while node != root, let parent = GetParent(node), let sizer = Win32NaturalSizer(container: parent) {
            value = sizer.record(child: node, natural: value, in: parent)
            parentOf[node] = parent
            natural[parent] = value
            node = parent
        }
    }
    // Only what reaches `root`: a container between that doesn't take part
    // keeps its size, as with a change after the build.
    func reachesRoot(_ h: HWND) -> Bool {
        var node = h
        while node != root { guard let p = parentOf[node] else { return false }; node = p }
        return true
    }
    // A changed window no layout here reaches (a container above it
    // doesn't take part: a Grid, a Form) gets its new size back: too large
    // for that container, as before, not cut off (#654 review).
    defer {
        for (leaf, size) in changes where !reachesRoot(leaf) {
            SetWindowPos(leaf, nil, 0, 0, size.width, size.height, UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
        }
    }
    guard let top = natural[root] else { return }
    SetWindowPos(root, nil, 0, 0, top.width, top.height, UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
    var childrenOf: [HWND: [HWND]] = [:]
    for (child, parent) in parentOf where reachesRoot(child) { childrenOf[parent, default: []].append(child) }
    var queue = [root]
    while !queue.isEmpty {
        let container = queue.removeFirst()
        guard let children = childrenOf[container] else { continue }
        if winScrollViewState(of: container) == nil {
            for child in children {
                let size = natural[child]!
                let current = windowSize(of: child)
                let width = shouldExpandWidth(child) ? max(current.width, size.width) : size.width
                let height = shouldExpandHeight(child) ? max(current.height, size.height) : size.height
                SetWindowPos(child, nil, 0, 0, width, height, UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
            }
        }
        relayout(container)
        queue.append(contentsOf: children)
    }
}

private let contentFittingPropName: UnsafePointer<WCHAR> = {
    "SwiftUIFitsContent".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Make `window` take the size of its one child, its content, plus `inset`
/// on each side, as the content's natural size changes: a popover.
func winFitToContent(_ window: HWND, inset: Int32) {
    SetPropW(window, contentFittingPropName, HANDLE(bitPattern: Int(inset) + 1))
}

/// The inset `window` keeps around its content, if it takes its size.
func winContentFittingInset(of window: HWND) -> Int32? {
    guard let value = GetPropW(window, contentFittingPropName) else { return nil }
    return Int32(Int(bitPattern: value) - 1)
}

/// Size `window`, marked by `winFitToContent`, to `content` of natural size
/// `natural`, as SwiftUI sizes a popover: never smaller than 36pt each way,
/// a List at its ideal 276pt, and no larger than the screen's work area.
/// Moved up or left as needed to stay on it.
func winFitWindow(_ window: HWND, toContent content: HWND, natural: WinSize) {
    guard let inset = winContentFittingInset(of: window) else { return }
    let style = DWORD(truncatingIfNeeded: GetWindowLongW(window, GWL_STYLE))
    let exStyle = DWORD(truncatingIfNeeded: GetWindowLongW(window, GWL_EXSTYLE))
    var contentSize = natural
    let smallest = px(36, for: window) - 2 * inset
    contentSize.width = max(contentSize.width, smallest)
    contentSize.height = max(contentSize.height, smallest)
    if winContainsList(content) {
        let ideal = px(276, for: window) - 2 * inset
        contentSize.width = max(contentSize.width, ideal)
        contentSize.height = max(contentSize.height, ideal)
    }

    var info = MONITORINFO()
    info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
    GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &info)
    let work = info.rcWork
    // Its border is outside its client area.
    var border = RECT()
    AdjustWindowRectEx(&border, style, false, exStyle)
    let extraW = (border.right - border.left) + 2 * inset
    let extraH = (border.bottom - border.top) + 2 * inset
    contentSize.width = min(contentSize.width, work.right - work.left - extraW)
    contentSize.height = min(contentSize.height, work.bottom - work.top - extraH)

    let width = contentSize.width + extraW, height = contentSize.height + extraH
    var current = RECT()
    GetWindowRect(window, &current)
    let x = max(work.left, min(current.left, work.right - width))
    let y = max(work.top, min(current.top, work.bottom - height))
    SetWindowPos(window, nil, x, y, width, height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    SetWindowPos(content, nil, inset, inset, contentSize.width, contentSize.height,
                 UINT(SWP_NOZORDER | SWP_NOACTIVATE))
}

/// Whether a List is in `hwnd`'s tree.
private func winContainsList(_ hwnd: HWND) -> Bool {
    if winLazyStackState(of: hwnd)?.isListStack == true { return true }
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        if winContainsList(c) { return true }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return false
}

/// Remove the mark `winFitToContent` set; before `window` is destroyed.
func winStopFittingToContent(_ window: HWND) {
    RemovePropW(window, contentFittingPropName)
}

/// Re-run a container's WM_SIZE layout at its current size.
private func relayout(_ container: HWND) {
    var r = RECT()
    GetClientRect(container, &r)
    let size = (UInt(UInt16(truncatingIfNeeded: r.bottom)) << 16) | UInt(UInt16(truncatingIfNeeded: r.right))
    SendMessageW(container, UINT(WM_SIZE), WPARAM(SIZE_RESTORED), LPARAM(Int(bitPattern: size)))
}

// MARK: - Text controls

/// Marks a Static whose size was measured with its HFONT through GDI
/// (`.font()`), rather than DirectWrite at creation.
let gdiMeasuredTextPropName: UnsafePointer<WCHAR> = {
    "SwiftUIGDIMeasuredText".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// The natural size a `Text` would have for `text`: for a Static, its
/// line in its own font as GDI draws it (`winTextLineSize`); a selectable
/// Text (an Edit, with margins of its own) as measured when created.
func winTextControlNaturalSize(_ hwnd: HWND, text: String) -> WinSize {
    if !win32IsSelectableText(hwnd),
       let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)))) {
        return winTextLineSize(hwnd, text: text, hfont: hfont)
    }
    let fontFamily = containsEmoji(text) ? "Segoe UI Emoji" : "Segoe UI"
    let measured = measureText(text, fontFamily: fontFamily, hwnd: GetParent(hwnd) ?? hwnd)
    let parent = GetParent(hwnd) ?? hwnd
    return WinSize(width: measured.width + px(4, for: parent), height: measured.height + px(2, for: parent))
}

/// `text` in `hfont` as a Static control draws it, unwrapped: GDI's
/// extent, with no padding, as SwiftUI sizes a text to its glyphs. Lines
/// break only at its newlines; the width is the widest line's. It's what
/// the text wrapping measures too (Win32TextWrapping.swift), so a text at
/// this width doesn't wrap. An empty text keeps a line's height.
func winTextLineSize(_ hwnd: HWND, text: String, hfont: HFONT) -> WinSize {
    let hdc = GetDC(hwnd)
    defer { ReleaseDC(hwnd, hdc) }
    let oldFont = SelectObject(hdc, hfont)
    defer { SelectObject(hdc, oldFont) }
    func line(_ s: String) -> RECT {
        var r = RECT(left: 0, top: 0, right: 100_000, bottom: 100_000)
        let units = Array(s.utf16) + [0]
        units.withUnsafeBufferPointer { buffer in
            _ = DrawTextW(hdc, buffer.baseAddress, -1, &r, UINT(DT_CALCRECT | DT_NOPREFIX))
        }
        return r
    }
    if text.isEmpty { return WinSize(width: 0, height: line("Ag").bottom) }
    let r = line(text)
    return WinSize(width: r.right, height: r.bottom)
}

/// A Static or Button sized for `text` in `hfont`, measured with GDI: a
/// Static (a Text) to its line, a Button with room for its bezel.
func winGDITextControlSize(_ hwnd: HWND, text: String, hfont: HFONT, className: String) -> WinSize {
    if className == "Static" { return winTextLineSize(hwnd, text: text, hfont: hfont) }
    let hdc = GetDC(hwnd)
    defer { ReleaseDC(hwnd, hdc) }
    let oldFont = SelectObject(hdc, hfont)
    defer { SelectObject(hdc, oldFont) }

    var size = SIZE()
    let units = Array(text.utf16)
    units.withUnsafeBufferPointer { buffer in
        _ = win32_GetTextExtentPoint32W(hdc, buffer.baseAddress, Int32(units.count), &size)
    }
    let widthPadding: Int32 = px(className == "Button" ? 24 : 4, for: hwnd)
    let heightPadding: Int32 = px(className == "Button" ? 12 : 2, for: hwnd)
    return WinSize(width: size.cx + widthPadding, height: size.cy + heightPadding)
}
