import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import Foundation

// MARK: - Virtualized LazyVStack (#287, phase 1)
//
// A `LazyVStack` inside a vertical `ScrollView` builds only the rows that
// intersect the scroll view's visible area plus an overscan margin (half a
// viewport each way), and destroys rows that scroll out of it (after the
// current message, so a transient layout size doesn't destroy rows).
//
// - The ScrollView tells the stack about its viewport after every scroll,
//   resize and layout (`Win32ViewportObserver`).
// - Each row has a lifecycle of its own (`Win32LazyRows`, a port of GTK4's
//   `GTKLazyRows`), kept in the parent pass's lifecycle by the container's
//   identity. Building a row is a pass of that lifecycle: its views appear.
//   Destroying a row scrolled out ends its appearance (`endAppearance`):
//   its views disappear, its state stays. A parent pass starts a generation:
//   rows whose path left the data are torn down.
// - A parent full rebuild recreates the stack window. The rows alive before
//   it are built again first, by the same lifecycles, so nothing appears or
//   disappears.
// - Rows built on scroll run under the context captured when the stack was
//   rendered (`Win32DeferredRenderContext`): environment, animation,
//   navigation context, and the host, for dependency tracking.
// - A row holding the focus or the mouse capture (an IME composition, a
//   drag, a press) is pinned: it isn't destroyed while scrolled out, until
//   the next viewport update after that ends.
//
// A LazyVStack not in a vertical ScrollView builds every row, as before.

// MARK: - Pass lifecycle

/// The type a lazy container records its identity with.
enum Win32LazyContainerMarker {}

/// The lazy rows being built, innermost last: each with the host that was
/// rendering when it started, and the host that owns the container (whose
/// full rebuild renders the row again). Render thread only.
private var win32LazyRowStack: [(row: Win32Lifecycle, rendering: Win32ViewHost?, owner: Win32ViewHost?)] = []

/// The lifecycle of the innermost pass in progress: a lazy row's while it
/// builds (even during a host's pass), else the rendering host's (also a
/// stateful child's host inside a row being built). For what a view keeps
/// by identity: its recorder, appearance and restorable state.
func win32CurrentPassLifecycle() -> Win32Lifecycle? {
    let host = Win32ViewHost.current
    if let building = win32LazyRowStack.last, building.rendering === host { return building.row }
    return host?.lifecycle ?? win32LazyRowStack.last?.row
}

/// The host whose full rebuild renders the innermost pass in progress
/// again: the rendering host, or for a lazy row being built, the host that
/// owns its container. Nil when there is none.
func win32CurrentPassHost() -> Win32ViewHost? {
    let host = Win32ViewHost.current
    if let building = win32LazyRowStack.last, building.rendering === host { return building.owner }
    return host
}

/// Build a lazy row as a pass of its lifecycle. Returns the row's window
/// and the pass's actions, to run once it is in place.
private func win32BuildLazyRow(_ row: Win32Lifecycle, owner: Win32ViewHost?,
                               _ build: () -> HWND?) -> (HWND?, ViewAppearanceActions) {
    row.recorder.beginPass()
    win32LazyRowStack.append((row, Win32ViewHost.current, owner))
    let hwnd = build()
    win32LazyRowStack.removeLast()
    let actions = row.commit(row.recorder.endPass())
    row.lazyRowAlive = true
    return (hwnd, actions)
}

/// Run `actions` from the message loop of `hwnd`'s root window, after the
/// current work. Posted, so they keep their order with the other actions.
private func win32PostAppearanceActions(_ actions: ViewAppearanceActions, from hwnd: HWND) {
    guard !actions.isEmpty else { return }
    runOnMainThread(hwnd: findRootWindow(from: hwnd)) { actions.run() }
}

// MARK: - Rows

/// A lazy container's rows across its parent's passes (port of GTK4's
/// `GTKLazyRows`).
///
/// Each row gets a lifecycle of its own, like a small host: a row's build is
/// a pass of that lifecycle, so the stateful views in the row restore their
/// state by identity, relative to the row. A row is identified as it would
/// be in an eager container: `.element(id)` for a data row, `.child(index)`
/// for a plain one. So its state follows its data when rows are inserted or
/// reordered.
final class Win32LazyRows {
    private var rows: [ViewPath: Win32Lifecycle] = [:]
    /// The row index that claimed each path in this generation.
    private var claims: [ViewPath: Int] = [:]
    /// Measured row heights in pixels, by path. Kept across generations, so
    /// a new stack (a parent rebuild) lays the rows out where the old one
    /// had them, and the kept scroll offset shows the same rows.
    var heights: [ViewPath: Int32] = [:]

    /// Start a generation: the container now has the rows at `present`.
    /// Rows whose path is gone are torn down.
    func beginGeneration(rows present: [ViewPath]) -> ViewAppearanceActions {
        claims = [:]
        let keep = Set(present)
        var actions = ViewAppearanceActions()
        for path in Array(rows.keys) where !keep.contains(path) {
            if let gone = rows.removeValue(forKey: path) {
                gone.lazyRowAlive = false
                actions.disappear += gone.teardown().disappear
            }
        }
        for path in Array(heights.keys) where !keep.contains(path) {
            heights[path] = nil
        }
        return actions
    }

    /// The lifecycle of row `index` at `path`, or nil when another row of
    /// this generation already claimed the path (duplicate data ids).
    func row(at path: ViewPath, index: Int) -> Win32Lifecycle? {
        if let owner = claims[path], owner != index { return nil }
        claims[path] = index
        if let existing = rows[path] { return existing }
        let created = Win32Lifecycle()
        rows[path] = created
        return created
    }

    /// Whether the row at `path` was built and hasn't disappeared since.
    func isAlive(_ path: ViewPath) -> Bool {
        rows[path]?.lazyRowAlive ?? false
    }

    func teardown() -> ViewAppearanceActions {
        var actions = ViewAppearanceActions()
        for row in rows.values {
            row.lazyRowAlive = false
            actions.disappear += row.teardown().disappear
        }
        rows = [:]
        claims = [:]
        heights = [:]
        return actions
    }

    /// The container's rows disappear but keep their state (its own row
    /// scrolled out of an outer lazy stack).
    func endAppearance() -> ViewAppearanceActions {
        var actions = ViewAppearanceActions()
        for row in rows.values where row.lazyRowAlive {
            row.lazyRowAlive = false
            actions.disappear += row.endAppearance().disappear
        }
        return actions
    }
}

/// Every row's path below the container, by index: `.element(id)` for
/// identified or hashable data, else `.child(index)`.
func win32LazyRowPaths<Data>(_ items: [Data]) -> [ViewPath] {
    items.enumerated().map { index, item in
        func id<T: Identifiable>(_ value: T) -> AnyHashable { AnyHashable(value.id) }
        if let identifiable = item as? any Identifiable {
            return ViewPath([.element(id(identifiable))])
        }
        if let hashable = item as? AnyHashable {
            return ViewPath([.element(hashable)])
        }
        return ViewPath([.child(index)])
    }
}

// MARK: - Deferred render context

/// What a row built on scroll, long after the body pass that rendered its
/// container, renders under (port of GTK4's `GTKDeferredRenderContext`).
/// Without it a lazily built row loses `.environmentObject` / `.environment`
/// values set above the container, a `NavigationLink` has no stack, and
/// state read only by rows never rebuilds the container.
/// (Foreground color reaches rows through the window tree, WM_CTLCOLOR*.)
final class Win32DeferredRenderContext {
    private let environment: EnvironmentValues
    private let animation: Animation?
    private weak var navigationContext: Win32NavigationContext?
    /// The host whose pass rendered the container.
    private(set) weak var host: Win32ViewHost?

    init() {
        environment = getCurrentEnvironment()
        animation = getCurrentAnimation()
        navigationContext = getCurrentNavigationContext()
        host = win32CurrentPassHost()
    }

    func render<R>(_ body: () -> R) -> R {
        let previousEnvironment = getCurrentEnvironment()
        let previousAnimation = getCurrentAnimation()
        let previousNavigation = getCurrentNavigationContext()
        setCurrentEnvironment(environment)
        setCurrentAnimation(animation)
        setCurrentNavigationContext(navigationContext)
        defer {
            setCurrentEnvironment(previousEnvironment)
            setCurrentAnimation(previousAnimation)
            setCurrentNavigationContext(previousNavigation)
        }
        if let host { return host.trackDeferredChildRender(body) }
        return body()
    }
}

// MARK: - Stack

/// A built row.
private final class Win32LazyBuiltRow {
    let hwnd: HWND?
    let lifecycle: Win32Lifecycle
    /// The lifecycle isn't kept in the rows (a duplicate path): its views
    /// disappear when this window goes, whatever the reason.
    let isThrowaway: Bool
    let naturalWidth: Int32
    /// Where the row was last laid out.
    var y: Int32 = 0

    init(hwnd: HWND?, lifecycle: Win32Lifecycle, isThrowaway: Bool, naturalWidth: Int32) {
        self.hwnd = hwnd
        self.lifecycle = lifecycle
        self.isThrowaway = isThrowaway
        self.naturalWidth = naturalWidth
    }
}

/// A virtualized LazyVStack's window state.
final class Win32LazyStackState: Win32ViewportObserver {
    let hwnd: HWND
    private let hInstance: HINSTANCE
    private let paths: [ViewPath]
    private let makeRow: (Int, RenderContext) -> HWND?
    private let rows: Win32LazyRows
    /// The rows belong to this window (rendered outside any pass): they go
    /// with it.
    private let ownsRows: Bool
    private let context: Win32DeferredRenderContext
    /// The enclosing vertical ScrollView's window.
    let scrollView: HWND
    /// Its state. In virtual mode (`scrollState.virtualContent` is this
    /// stack) this window fills the visible area, and the rows sit at their
    /// content y minus the scroll position.
    fileprivate weak var scrollState: ScrollViewState?
    private var isVirtual: Bool { scrollState?.virtualContent === self }
    /// Where this window's origin is in the content: the scroll position
    /// in virtual mode, else 0 (the window is the content). An offset being
    /// restored (#220) counts already: the scroll view applies it on its
    /// next resize, and rows built for the top in the meantime would only
    /// appear to disappear again.
    private var contentOrigin: Int32 {
        guard isVirtual, let scrollState else { return 0 }
        return scrollState.requestedY ?? scrollState.scrollY
    }

    private var built: [Int: Win32LazyBuiltRow] = [:]
    private var naturalWidth: Int32 = 0
    private var totalHeight: Int32 = 0
    private var isCreating = true
    private var isDestroyed = false
    private var isUpdating = false
    private var needsUpdate = false
    private var trimScheduled = false

    var naturalSize: WinSize { WinSize(width: naturalWidth, height: totalHeight) }

    /// The indices of the rows built now.
    var builtIndices: [Int] { built.keys.sorted() }

    fileprivate init(hwnd: HWND, hInstance: HINSTANCE, paths: [ViewPath],
                     makeRow: @escaping (Int, RenderContext) -> HWND?,
                     rows: Win32LazyRows, ownsRows: Bool,
                     context: Win32DeferredRenderContext, scrollView: HWND,
                     alignment: HorizontalAlignment, spacing: Int32) {
        self.hwnd = hwnd
        self.hInstance = hInstance
        self.paths = paths
        self.makeRow = makeRow
        self.rows = rows
        self.ownsRows = ownsRows
        self.context = context
        self.scrollView = scrollView
        self.alignment = alignment
        self.spacing = spacing
    }

    /// Where rows narrower than the stack go (#296).
    private let alignment: HorizontalAlignment
    /// The space between rows, in pixels (#296).
    private let spacing: Int32

    // MARK: Geometry

    /// The height used for rows not measured: the average measured height,
    /// or 44 pt before any row is measured.
    private func estimatedHeight() -> Int32 {
        var sum: Int64 = 0
        var count: Int64 = 0
        for path in paths {
            if let h = rows.heights[path] { sum += Int64(h); count += 1 }
        }
        guard count > 0 else { return px(44, for: hwnd) }
        return Int32(max(1, sum / count))
    }

    /// Each row's top, plus the total height at the end. The spacing goes
    /// between rows, not after the last.
    private func offsets() -> [Int32] {
        let estimate = estimatedHeight()
        var ys = [Int32](repeating: 0, count: paths.count + 1)
        var y: Int32 = 0
        for (i, path) in paths.enumerated() {
            if i > 0 { y += spacing }
            ys[i] = y
            y += rows.heights[path] ?? estimate
        }
        ys[paths.count] = y
        return ys
    }

    /// The scroll view's visible area in content coordinates (the rows'
    /// offsets), or nil before the scroll view is laid out.
    private func visibleRange() -> (top: Int32, bottom: Int32)? {
        guard IsWindow(scrollView) else { return nil }
        var rect = RECT()
        GetClientRect(scrollView, &rect)
        guard rect.bottom - rect.top > 0 else { return nil }
        withUnsafeMutablePointer(to: &rect) { ptr in
            ptr.withMemoryRebound(to: POINT.self, capacity: 2) { points in
                _ = MapWindowPoints(scrollView, hwnd, points, 2)
            }
        }
        let origin = contentOrigin
        return (rect.top + origin, rect.bottom + origin)
    }

    /// The indices of the rows intersecting `top..<bottom`.
    private func indices(from top: Int32, to bottom: Int32, ys: [Int32]) -> Range<Int> {
        let count = paths.count
        guard count > 0, bottom > top else { return 0..<0 }
        // First row whose bottom is below `top`.
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ys[mid + 1] <= top { lo = mid + 1 } else { hi = mid }
        }
        let first = lo
        var last = first
        while last < count, ys[last] < bottom { last += 1 }
        return first..<last
    }

    // MARK: Building

    /// Build the first rows, while the stack is created. The rows alive
    /// before (a parent rebuild) are built again; otherwise the rows from
    /// the top that can fill the root window.
    fileprivate func buildInitialRows() {
        let alive = paths.indices.filter { rows.isAlive(paths[$0]) }
        if !alive.isEmpty {
            for i in alive { buildRow(i) }
        } else {
            var rootRect = RECT()
            GetClientRect(findRootWindow(from: hwnd), &rootRect)
            // Nothing below the root window's height can be visible yet;
            // the first viewport update adds the overscan.
            var limit = rootRect.bottom - rootRect.top
            if limit <= 0 { limit = px(600, for: hwnd) }
            var y: Int32 = 0
            var i = 0
            while i < paths.count, y < limit {
                buildRow(i)
                y += rows.heights[paths[i]] ?? 0
                i += 1
            }
        }
        let ys = offsets()
        totalHeight = ys[paths.count]
        SetWindowPos(hwnd, nil, 0, 0, naturalWidth, totalHeight,
                     UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
        layoutRows(ys)
        isCreating = false
    }

    private func buildRow(_ index: Int) {
        guard built[index] == nil else { return }
        let path = paths[index]
        let kept = rows.row(at: path, index: index)
        let lifecycle = kept ?? Win32Lifecycle()
        let rowContext = RenderContext(parent: hwnd, hInstance: hInstance)
        let owner = context.host
        let build = { [makeRow] in
            win32BuildLazyRow(lifecycle, owner: owner) { makeRow(index, rowContext) }
        }
        // While the stack is created, the rendering pass's context is the
        // current one; later, the captured one.
        let (rowHwnd, actions) = isCreating ? build() : context.render(build)

        var width: Int32 = 0
        if let rowHwnd {
            let size = windowSize(of: rowHwnd)
            width = size.width
            rows.heights[path] = size.height
            naturalWidth = max(naturalWidth, size.width)
            // Keep the rows' windows in index order (tab order, and the
            // order focus restore counts controls in).
            let previous = built.filter { $0.key < index && $0.value.hwnd != nil }.max { $0.key < $1.key }
            SetWindowPos(rowHwnd, previous?.value.hwnd, 0, 0, 0, 0,
                         UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
        } else {
            rows.heights[path] = 0
        }
        built[index] = Win32LazyBuiltRow(hwnd: rowHwnd, lifecycle: lifecycle,
                                         isThrowaway: kept == nil, naturalWidth: width)
        win32PostAppearanceActions(actions, from: hwnd)
    }

    /// Destroy a row scrolled out of view: its views disappear, its state
    /// stays.
    private func destroyRow(_ index: Int) {
        guard let row = built.removeValue(forKey: index) else { return }
        if let rowHwnd = row.hwnd { DestroyWindow(rowHwnd) }
        row.lifecycle.lazyRowAlive = false
        win32PostAppearanceActions(row.lifecycle.endAppearance(), from: hwnd)
    }

    /// A row holding the focus or the mouse capture (a composition, a drag,
    /// a press) stays while scrolled out.
    private func isPinned(_ row: Win32LazyBuiltRow) -> Bool {
        guard let rowHwnd = row.hwnd else { return false }
        if let focus = GetFocus(), focus == rowHwnd || IsChild(rowHwnd, focus) { return true }
        if let capture = GetCapture(), capture == rowHwnd || IsChild(rowHwnd, capture) { return true }
        return false
    }

    // MARK: Viewport

    func viewportChanged() {
        update()
    }

    /// Build the rows that came into the viewport (plus overscan), destroy
    /// those that left it, and lay them out. Reentrant calls (the scroll
    /// view laying out again while this changes the content height) run
    /// another round instead.
    func update() {
        guard !isCreating, !isDestroyed else { return }
        if isUpdating {
            needsUpdate = true
            return
        }
        isUpdating = true
        defer { isUpdating = false }
        var rounds = 0
        repeat {
            needsUpdate = false
            updateOnce()
            rounds += 1
        } while needsUpdate && rounds < 4 && !isDestroyed
    }

    private func updateOnce() {
        guard let visible = visibleRange() else { return }
        let overscan = (visible.bottom - visible.top) / 2
        let top = visible.top - overscan
        let bottom = visible.bottom + overscan

        // The first row in view keeps its place on screen when rows above
        // it are measured.
        let anchor = built.filter { $0.value.hwnd != nil && $0.value.y + (rows.heights[paths[$0.key]] ?? 0) > visible.top }
            .min { $0.key < $1.key }
        let anchorIndex = anchor?.key
        let anchorY = anchor?.value.y

        var ys = offsets()
        var wanted = indices(from: top, to: bottom, ys: ys)
        if built.keys.contains(where: { !wanted.contains($0) }) { scheduleTrim() }
        var measuredDifferently = false
        let estimate = estimatedHeight()
        for index in wanted where built[index] == nil {
            let before = rows.heights[paths[index]] ?? estimate
            buildRow(index)
            if rows.heights[paths[index]] != before { measuredDifferently = true }
        }
        if measuredDifferently {
            ys = offsets()
            wanted = indices(from: top, to: bottom, ys: ys)
            if wanted.contains(where: { built[$0] == nil }) { needsUpdate = true }
        }
        layoutRows(ys)

        let newTotal = ys[paths.count]
        if newTotal != totalHeight {
            totalHeight = newTotal
            winPropagateNaturalSize(of: hwnd, to: naturalSize)
        }
        if let anchorIndex, let anchorY, let row = built[anchorIndex], row.y != anchorY {
            winScrollViewShiftOffset(scrollView, by: row.y - anchorY)
            needsUpdate = true
        }
    }

    /// Destroy the rows out of range once the current work is done, not
    /// right away: a layout passes through transient sizes (a new tree is
    /// laid out at its natural size before its parent sizes it), and a row
    /// out of a transient viewport must not disappear only to appear again.
    private func scheduleTrim() {
        guard !trimScheduled else { return }
        trimScheduled = true
        runOnMainThread(hwnd: findRootWindow(from: hwnd)) { [weak self] in
            guard let self else { return }
            self.trimScheduled = false
            self.trim()
        }
    }

    /// Destroy the rows out of the viewport plus overscan, unless pinned.
    private func trim() {
        guard !isDestroyed, !isUpdating, let visible = visibleRange() else { return }
        let overscan = (visible.bottom - visible.top) / 2
        let wanted = indices(from: visible.top - overscan, to: visible.bottom + overscan, ys: offsets())
        for (index, row) in built where !wanted.contains(index) && !isPinned(row) {
            destroyRow(index)
        }
    }

    /// Place the built rows: at their offsets, full width if they expand,
    /// else at their natural width, placed by the stack's alignment.
    fileprivate func layoutRows(_ ys: [Int32]? = nil) {
        let ys = ys ?? offsets()
        var client = RECT()
        GetClientRect(hwnd, &client)
        let stackW = client.right - client.left
        let origin = contentOrigin
        var frames: [(hwnd: HWND, x: Int32, y: Int32, width: Int32, height: Int32)] = []
        frames.reserveCapacity(built.count)
        for (index, row) in built {
            row.y = ys[index]
            guard let rowHwnd = row.hwnd else { continue }
            let height = rows.heights[paths[index]] ?? 0
            var width = row.naturalWidth
            var x: Int32 = 0
            if stackW > 0 {
                if shouldExpandWidth(rowHwnd) {
                    width = stackW
                } else {
                    width = min(width, stackW)
                    switch alignment {
                    case .leading: x = 0
                    case .center: x = (stackW - width) / 2
                    case .trailing: x = stackW - width
                    }
                }
            }
            frames.append((rowHwnd, x, ys[index] - origin, width, height))
        }
        // One batch: in virtual mode every scroll step moves every built
        // row. If the batch fails (it is then discarded), move them one by
        // one.
        let flags = UINT(SWP_NOZORDER | SWP_NOACTIVATE)
        var batch = BeginDeferWindowPos(Int32(frames.count))
        for f in frames {
            guard let pending = batch else { break }
            batch = DeferWindowPos(pending, f.hwnd, nil, f.x, f.y, f.width, f.height, flags)
        }
        if let batch, EndDeferWindowPos(batch) { return }
        for f in frames {
            SetWindowPos(f.hwnd, nil, f.x, f.y, f.width, f.height, flags)
        }
    }

    /// A built row's natural size changed (its host rebuilt).
    func rowNaturalSizeChanged(_ child: HWND, to natural: WinSize) {
        guard let index = built.first(where: { $0.value.hwnd == child })?.key else { return }
        rows.heights[paths[index]] = natural.height
        naturalWidth = max(naturalWidth, natural.width)
        totalHeight = offsets()[paths.count]
    }

    fileprivate func destroyed() {
        isDestroyed = true
        if ownsRows {
            win32PostAppearanceActions(rows.teardown(), from: hwnd)
        } else {
            // Kept rows stay alive for the next generation (a parent
            // rebuild builds them again). A throwaway row's views go now.
            for row in built.values where row.isThrowaway {
                win32PostAppearanceActions(row.lifecycle.endAppearance(), from: hwnd)
            }
        }
        built = [:]
    }
}

// MARK: - Window

private let lazyStackSubclassID: UINT_PTR = 1

private let lazyStackProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0 {
            let state = Unmanaged<Win32LazyStackState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            state.layoutRows()
            state.update()
        }
        return 0

    case UINT(WM_MOVE):
        if dwRefData != 0 {
            Unmanaged<Win32LazyStackState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue().update()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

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
            let state = Unmanaged<Win32LazyStackState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            )
            state.takeUnretainedValue().destroyed()
            state.release()
        }
        RemoveWindowSubclass(hwnd, lazyStackProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// The lazy stack state of `hwnd`, if it is a virtualized LazyVStack.
func winLazyStackState(of hwnd: HWND) -> Win32LazyStackState? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, lazyStackProc, lazyStackSubclassID, &ref), ref != 0 else { return nil }
    return Unmanaged<Win32LazyStackState>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
}

/// The nearest ScrollView window above `hwnd` (inclusive), if it scrolls
/// vertically.
private func winEnclosingVerticalScrollView(from hwnd: HWND) -> HWND? {
    var current: HWND? = hwnd
    while let window = current {
        if winScrollViewState(of: window) != nil {
            let style = DWORD(truncatingIfNeeded: win32_GetWindowLongPtrW(window, GWL_STYLE))
            return style & DWORD(WS_VSCROLL) != 0 ? window : nil
        }
        current = GetParent(window)
    }
    return nil
}

/// A virtualized LazyVStack in `context`, or nil when it isn't inside a
/// vertical ScrollView (the caller builds every row then).
func winCreateVirtualizedLazyVStack<Data, Content: View>(
    items: [Data], contentBuilder: @escaping (Data) -> Content,
    alignment: HorizontalAlignment = .center, spacing: Int = 0, in context: RenderContext
) -> HWND? {
    guard let scrollView = winEnclosingVerticalScrollView(from: context.parent),
          let scrollState = winScrollViewState(of: scrollView) else { return nil }
    registerStackClassIfNeeded(hInstance: context.hInstance)
    let hwnd = CreateWindowExW(
        0, stackContainerClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
        0, 0, 0, 0,
        context.parent, nil, context.hInstance, nil
    )!

    let paths = win32LazyRowPaths(items)
    let passRows = win32CurrentPassLifecycle()?.lazyRows()
    let rows = passRows ?? Win32LazyRows()
    win32PostAppearanceActions(rows.beginGeneration(rows: paths), from: hwnd)

    let state = Win32LazyStackState(
        hwnd: hwnd, hInstance: context.hInstance, paths: paths,
        makeRow: { index, rowContext in winRenderView(contentBuilder(items[index]), in: rowContext) },
        rows: rows, ownsRows: passRows == nil,
        context: Win32DeferredRenderContext(), scrollView: scrollView,
        alignment: alignment, spacing: px(Double(resolveStackSpacing(spacing)), for: context.parent)
    )
    let statePtr = Unmanaged.passRetained(state).toOpaque()
    SetWindowSubclass(hwnd, lazyStackProc, lazyStackSubclassID, DWORD_PTR(UInt(bitPattern: statePtr)))
    state.scrollState = scrollState
    scrollState.addViewportObserver(state)

    state.buildInitialRows()
    // Rows are laid out across the stack's width (placed by the alignment
    // unless they expand), so the stack takes the scroll content's width.
    markExpandWidth(hwnd)
    return hwnd
}
