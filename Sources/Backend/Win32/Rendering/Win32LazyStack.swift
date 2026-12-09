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
// A LazyVGrid in a vertical ScrollView is virtualized the same way, a
// line of cells at a time: its items sit in lines of its columns' tracks
// (`Win32LazyLines`), and a line is as tall as its tallest cell.
//
// A LazyVStack or LazyVGrid not in a vertical ScrollView builds every row
// (cell), as before.
//
// A host's full rebuild doesn't recreate its lazy stacks (#287 phase 3b).
// It sets them aside before destroying its old tree (`win32ParkLazyStacks`),
// and the new render adopts the stack kept for the same rows (its identity
// in the pass) with the new data. A built row stays as it is when its view
// describes the same as when it was built, in the same environment; a row
// whose path left the data goes; any other row is rebuilt in place, as a
// pass of its lifecycle (its state kept, nothing appears or disappears).
// As in SwiftUI, a LazyVStack or LazyVGrid keeps its visible rows where they
// are on screen when items are inserted or removed above them: the scroll
// offset moves by as much as they did. A List keeps the offset instead, as
// SwiftUI's does, so its rows move.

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
/// and the pass's actions, to run once it is in place. A TabView builds its
/// pages this way too (#290).
func win32BuildLazyRow(_ row: Win32Lifecycle, owner: Win32ViewHost?,
                               _ build: () -> HWND?) -> (HWND?, ViewAppearanceActions) {
    row.recorder.beginPass()
    win32LazyRowStack.append((row, Win32ViewHost.current, owner))
    let hwnd = build()
    win32LazyRowStack.removeLast()
    let actions = row.commit(row.recorder.endPass())
    row.lazyRowAlive = true
    return (hwnd, actions)
}

/// While above zero, views rendered now are built only to be measured and
/// thrown away (a TabView's hidden page, #290): their appearance actions
/// don't run. Render thread only.
var win32AppearanceSuppression = 0

/// Build in `body` views that are only measured and thrown away: their
/// appearance actions, and their stateful children's, don't run.
func win32WithoutAppearance<R>(_ body: () -> R) -> R {
    win32AppearanceSuppression += 1
    defer { win32AppearanceSuppression -= 1 }
    return body()
}

/// Run `actions` from the message loop of `hwnd`'s root window, after the
/// current work. Posted, so they keep their order with the other actions.
func win32PostAppearanceActions(_ actions: ViewAppearanceActions, from hwnd: HWND) {
    guard !actions.isEmpty, win32AppearanceSuppression == 0 else { return }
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

    /// The environment as a value, for telling whether rows rendered under
    /// this context would render the same under another
    /// (`win32EnvironmentSignature`).
    private(set) lazy var environmentSignature = win32EnvironmentSignature(environment)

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

// MARK: - Environment signature

/// `environment` as a value: each entry by its value, an object by its
/// identity. A closure prints as `(Function)`, so two environments that
/// differ only in a closure compare equal; a view with its own host already
/// keeps such a closure from its environment when its parent updates
/// narrowly. An object inside a value (a struct holding a class) is
/// compared by its type only.
func win32EnvironmentSignature(_ environment: EnvironmentValues) -> String {
    var parts: [String] = []
    for child in Mirror(reflecting: environment).children {
        guard let entries = child.value as? [ObjectIdentifier: Any] else {
            parts.append("\(child.label ?? "") \(String(reflecting: child.value))")
            continue
        }
        for key in entries.keys.sorted() {
            let value = entries[key]!
            let described = type(of: value) is AnyObject.Type
                ? "@\(ObjectIdentifier(value as AnyObject))"
                : String(reflecting: value)
            parts.append("\(child.label ?? "") \(key) \(described)")
        }
    }
    return parts.joined(separator: "\n")
}

/// What a row's view shows, as a value (`winStructure`), when it can be
/// compared: nil when it has a view the descriptors don't capture, or a
/// button's action or a slider's binding (not values).
func win32RowSignature<V: View>(_ view: V) -> [String]? {
    let described = winDescribeView(view)
    guard winLabelIsComparedByValue(described) else { return nil }
    return winStructure(of: described)
}

// MARK: - Stack

/// How a virtualized lazy container places its items: in lines down the
/// container, each line's items in tracks across it.
enum Win32LazyLines {
    /// A LazyVStack: one item per line, placed by the alignment across the
    /// full width.
    case stack(HorizontalAlignment)
    /// A LazyVGrid: a line of cells, one per column, the columns' tracks
    /// laid out across the width as an eager grid's (`win32GridTracks`).
    case grid([GridItem], defaultAlignment: Alignment)
}

/// A built row.
private final class Win32LazyBuiltRow {
    let hwnd: HWND?
    let lifecycle: Win32Lifecycle
    let path: ViewPath
    /// What its view showed when it was built (`win32RowSignature`); nil
    /// when that can't be compared, so it's rebuilt on adoption.
    let signature: [String]?
    /// The lifecycle isn't kept in the rows (a duplicate path): its views
    /// disappear when this window goes, whatever the reason.
    let isThrowaway: Bool
    let naturalWidth: Int32
    /// Where the row was last laid out.
    var y: Int32 = 0

    init(hwnd: HWND?, lifecycle: Win32Lifecycle, path: ViewPath, signature: [String]?,
         isThrowaway: Bool, naturalWidth: Int32) {
        self.hwnd = hwnd
        self.lifecycle = lifecycle
        self.path = path
        self.signature = signature
        self.isThrowaway = isThrowaway
        self.naturalWidth = naturalWidth
    }
}

/// A virtualized LazyVStack's window state.
final class Win32LazyStackState: Win32ViewportObserver {
    let hwnd: HWND
    private let hInstance: HINSTANCE
    private var paths: [ViewPath]
    /// Builds row `index` in a context: its window, and its view's
    /// signature (`win32RowSignature`).
    private var makeRow: (Int, RenderContext) -> (HWND?, [String]?)
    /// Row `index`'s view's signature, without building it.
    private var describeRow: (Int) -> [String]?
    fileprivate let rows: Win32LazyRows
    /// The rows belong to this window (rendered outside any pass): they go
    /// with it.
    fileprivate let ownsRows: Bool
    private var context: Win32DeferredRenderContext
    /// The enclosing vertical ScrollView's window.
    private(set) var scrollView: HWND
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
    /// The widest row (cell) built so far.
    private var naturalWidth: Int32 = 0
    private var totalHeight: Int32 = 0
    /// While the stack is created, adopted or parked, viewport updates
    /// wait: a parked stack isn't under its scroll view, and rows it built
    /// would post their actions to the parking window.
    fileprivate var isCreating = true
    private var isDestroyed = false
    private var isUpdating = false
    private var needsUpdate = false
    /// Keeps its visible rows in place when the data changes above them
    /// (a LazyVStack's or LazyVGrid's); false for a List's, which keeps its
    /// scroll offset.
    fileprivate var keepsVisibleRows = true
    /// Recorded when parked: the built rows from the top of the visible
    /// area down, by path, at their content y then; and the scroll view
    /// they were in.
    private var anchors: [(path: ViewPath, y: Int32)] = []
    private var anchorScrollView: HWND?
    private var trimScheduled = false

    /// Its rows' width (a grid's: its natural columns'), and the height of
    /// its lines.
    var naturalSize: WinSize {
        switch lines {
        case .stack:
            return WinSize(width: naturalWidth, height: totalHeight)
        case .grid:
            let natural = tracks(across: 0).last.map { $0.offset + $0.length } ?? 0
            return WinSize(width: natural, height: totalHeight)
        }
    }

    /// The indices of the rows built now.
    var builtIndices: [Int] { built.keys.sorted() }

    fileprivate init(hwnd: HWND, hInstance: HINSTANCE, paths: [ViewPath],
                     makeRow: @escaping (Int, RenderContext) -> (HWND?, [String]?),
                     describeRow: @escaping (Int) -> [String]?,
                     rows: Win32LazyRows, ownsRows: Bool,
                     context: Win32DeferredRenderContext, scrollView: HWND,
                     lines: Win32LazyLines, spacing: Int32) {
        self.hwnd = hwnd
        self.hInstance = hInstance
        self.paths = paths
        self.makeRow = makeRow
        self.describeRow = describeRow
        self.rows = rows
        self.ownsRows = ownsRows
        self.context = context
        self.scrollView = scrollView
        self.lines = lines
        self.spacing = spacing
        loadMeasuredHeights()
    }

    /// Read the kept heights of the current paths, once (a parent rebuild);
    /// after this the geometry reads `measured`, not the path-keyed
    /// dictionary.
    private func loadMeasuredHeights() {
        measured = [Int32?](repeating: nil, count: paths.count)
        measuredSum = 0
        measuredCount = 0
        cachedOffsets = nil
        guard !rows.heights.isEmpty else { return }
        for (i, path) in paths.enumerated() {
            if let h = rows.heights[path] {
                measured[i] = h
                measuredSum += Int64(h)
                measuredCount += 1
            }
        }
    }

    /// Each row's measured height in pixels, by index (nil: not measured
    /// yet), mirroring `rows.heights` for this stack's paths. The geometry
    /// reads this array: hashing a `ViewPath` per item on every offset
    /// computation made scrolling and rebuilds slow in proportion to the
    /// data (13 µs per item at 10,000 items).
    private var measured: [Int32?] = []
    private var measuredSum: Int64 = 0
    private var measuredCount: Int64 = 0
    /// The lines' offsets, while no height and not the items per line
    /// changed (`offsets()`).
    private var cachedOffsets: (perLine: Int, ys: [Int32])?

    /// Record row `index`'s measured height.
    private func setMeasuredHeight(_ height: Int32, at index: Int) {
        rows.heights[paths[index]] = height
        if let old = measured[index] {
            guard old != height else { return }
            measuredSum -= Int64(old)
            measuredCount -= 1
        }
        measured[index] = height
        measuredSum += Int64(height)
        measuredCount += 1
        cachedOffsets = nil
    }

    /// How the items sit in lines (#296).
    private var lines: Win32LazyLines
    /// The space between lines, in pixels (#296).
    private var spacing: Int32

    // MARK: Geometry

    private var width: Int32 {
        var client = RECT()
        GetClientRect(hwnd, &client)
        return client.right - client.left
    }

    /// The tracks across `width` px (0: before the stack is sized, the
    /// natural ones): a stack's one, the full width; a grid's columns.
    private func tracks(across width: Int32) -> [Win32GridTrack] {
        switch lines {
        case .stack(let alignment):
            return [Win32GridTrack(offset: 0, length: width > 0 ? width : naturalWidth,
                                   alignment: win32GridAlignment(alignment))]
        case .grid(let items, _):
            return win32GridTracks(items, available: width > 0 ? width : nil, natural: naturalWidth,
                                   px: { [hwnd] in px($0, for: hwnd) })
        }
    }

    /// Items per line at the current width.
    private var perLine: Int { max(tracks(across: width).count, 1) }

    private var lineCount: Int { (paths.count + perLine - 1) / perLine }

    /// The height used for rows not measured: the average measured height,
    /// or 44 pt before any row is measured.
    private func estimatedHeight() -> Int32 {
        guard measuredCount > 0 else { return px(44, for: hwnd) }
        return Int32(max(1, measuredSum / measuredCount))
    }

    /// Line `line`'s height with `perLine` items a line: its tallest
    /// measured item's, or the estimate when none is measured.
    private func lineHeight(_ line: Int, perLine: Int, estimate: Int32) -> Int32 {
        var height: Int32?
        for i in line * perLine..<min((line + 1) * perLine, paths.count) {
            if let h = measured[i] { height = max(height ?? 0, h) }
        }
        return height ?? estimate
    }

    /// Each line's top, plus the total height at the end. The spacing goes
    /// between lines, not after the last. Cached until a height or the
    /// items per line change, so a scroll step that builds nothing doesn't
    /// walk every row.
    private func offsets() -> [Int32] {
        let perLine = self.perLine
        if let cached = cachedOffsets, cached.perLine == perLine { return cached.ys }
        let estimate = estimatedHeight()
        let count = (paths.count + perLine - 1) / perLine
        var ys = [Int32](repeating: 0, count: count + 1)
        var y: Int32 = 0
        for line in 0..<count {
            if line > 0 { y += spacing }
            ys[line] = y
            y += lineHeight(line, perLine: perLine, estimate: estimate)
        }
        ys[count] = y
        cachedOffsets = (perLine, ys)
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

    /// The indices of the items in the lines intersecting `top..<bottom`;
    /// `ys` are the lines' offsets.
    private func indices(from top: Int32, to bottom: Int32, ys: [Int32]) -> Range<Int> {
        let count = ys.count - 1
        guard count > 0, bottom > top else { return 0..<0 }
        // First line whose bottom is below `top`.
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ys[mid + 1] <= top { lo = mid + 1 } else { hi = mid }
        }
        let first = lo
        var last = first
        while last < count, ys[last] < bottom { last += 1 }
        let perLine = self.perLine
        return min(first * perLine, paths.count)..<min(last * perLine, paths.count)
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
            var line = 0
            while line * perLine < paths.count, y < limit {
                let perLine = self.perLine
                for i in line * perLine..<min((line + 1) * perLine, paths.count) { buildRow(i) }
                y += lineHeight(line, perLine: perLine, estimate: 0)
                line += 1
            }
        }
        let ys = offsets()
        totalHeight = ys[ys.count - 1]
        SetWindowPos(hwnd, nil, 0, 0, naturalSize.width, totalHeight,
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
        var signature: [String]?
        let build = { [makeRow] in
            win32BuildLazyRow(lifecycle, owner: owner) { () -> HWND? in
                let (rowHwnd, described) = makeRow(index, rowContext)
                signature = described
                return rowHwnd
            }
        }
        // While the stack is created, the rendering pass's context is the
        // current one; later, the captured one.
        let (rowHwnd, actions) = isCreating ? build() : context.render(build)

        var width: Int32 = 0
        if let rowHwnd {
            let size = windowSize(of: rowHwnd)
            width = size.width
            setMeasuredHeight(size.height, at: index)
            naturalWidth = max(naturalWidth, size.width)
            // Keep the rows' windows in index order (tab order, and the
            // order focus restore counts controls in).
            let previous = built.filter { $0.key < index && $0.value.hwnd != nil }.max { $0.key < $1.key }
            SetWindowPos(rowHwnd, previous?.value.hwnd, 0, 0, 0, 0,
                         UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
        } else {
            setMeasuredHeight(0, at: index)
        }
        built[index] = Win32LazyBuiltRow(hwnd: rowHwnd, lifecycle: lifecycle, path: path,
                                         signature: signature, isThrowaway: kept == nil,
                                         naturalWidth: width)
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
        let anchor = built.filter { $0.value.hwnd != nil && $0.value.y + (measured[$0.key] ?? 0) > visible.top }
            .min { $0.key < $1.key }
        let anchorIndex = anchor?.key
        let anchorY = anchor?.value.y

        var ys = offsets()
        var wanted = indices(from: top, to: bottom, ys: ys)
        if built.keys.contains(where: { !wanted.contains($0) }) { scheduleTrim() }
        var measuredDifferently = false
        let estimate = estimatedHeight()
        for index in wanted where built[index] == nil {
            let before = measured[index] ?? estimate
            buildRow(index)
            if measured[index] != before { measuredDifferently = true }
        }
        if measuredDifferently {
            ys = offsets()
            wanted = indices(from: top, to: bottom, ys: ys)
            if wanted.contains(where: { built[$0] == nil }) { needsUpdate = true }
        }
        layoutRows(ys)

        let newTotal = ys[ys.count - 1]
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
        guard !isDestroyed, !isUpdating, !isCreating, let visible = visibleRange() else { return }
        let overscan = (visible.bottom - visible.top) / 2
        let wanted = indices(from: visible.top - overscan, to: visible.bottom + overscan, ys: offsets())
        for (index, row) in built where !wanted.contains(index) && !isPinned(row) {
            destroyRow(index)
        }
    }

    /// Place the built rows (cells): in their line, at its offset, and in
    /// their track across it; filling the track if they expand, else at
    /// their natural width, placed by the alignment. In a grid, a cell
    /// shorter than its line is placed by the alignment too, or fills the
    /// line if it expands.
    fileprivate func layoutRows(_ ys: [Int32]? = nil) {
        let ys = ys ?? offsets()
        let tracks = self.tracks(across: width)
        let perLine = max(tracks.count, 1)
        let estimate = estimatedHeight()
        let origin = contentOrigin
        let defaultAlignment: Alignment
        switch lines {
        case .stack(let alignment): defaultAlignment = win32GridAlignment(alignment)
        case .grid(_, let alignment): defaultAlignment = alignment
        }
        var frames: [(hwnd: HWND, x: Int32, y: Int32, width: Int32, height: Int32)] = []
        frames.reserveCapacity(built.count)
        for (index, row) in built {
            let line = index / perLine
            guard line < ys.count - 1 else { continue }
            row.y = ys[line]
            guard let rowHwnd = row.hwnd else { continue }
            let track = tracks[index % perLine]
            let lineH = lineHeight(line, perLine: perLine, estimate: estimate)
            let natural = measured[index] ?? 0
            let height = shouldExpandHeight(rowHwnd) && perLine > 1 ? lineH : min(natural, lineH)
            let width = shouldExpandWidth(rowHwnd) ? track.length : min(row.naturalWidth, track.length)
            let fractions = win32AlignmentFractions(track.alignment ?? defaultAlignment)
            let x = track.offset + (track.length - width) * fractions.x / 2
            let y = ys[line] - origin + (lineH - height) * fractions.y / 2
            frames.append((rowHwnd, x, y, width, height))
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

    // MARK: Adoption (#287 phase 3b)

    /// Record where the visible rows are, before the stack is parked and
    /// its scroll view goes: adoption keeps the first of them still in the
    /// data in the same place on screen.
    fileprivate func recordAnchors() {
        anchors = []
        anchorScrollView = scrollView
        guard keepsVisibleRows, let visible = visibleRange() else { return }
        let ys = offsets()
        let perLine = self.perLine
        for index in built.keys.sorted() {
            let line = index / perLine
            guard line < ys.count - 1, ys[line + 1] > visible.top else { continue }
            anchors.append((paths[index], ys[line]))
        }
    }

    /// How far the recorded rows moved in the new data: the first one
    /// still built, its new offset less its old one.
    private func anchorShift(_ ys: [Int32]) -> Int32 {
        defer { anchors = [] }
        let perLine = self.perLine
        for anchor in anchors {
            guard let index = built.first(where: { $0.value.path == anchor.path })?.key,
                  index / perLine < ys.count - 1 else { continue }
            return ys[index / perLine] - anchor.y
        }
        return 0
    }

    /// Whether this stack lays its items out as `lines` would: a stack
    /// adopts a stack, a grid a grid.
    fileprivate func canAdopt(_ lines: Win32LazyLines) -> Bool {
        switch (self.lines, lines) {
        case (.stack, .stack), (.grid, .grid): return true
        default: return false
        }
    }

    /// Take this stack, set aside by its host's full rebuild, into the new
    /// render: under `parent`, in `scrollView`, with the new data, closures,
    /// configuration and context. Built rows stay if their path is still in
    /// the data and they render the same; the others go or are rebuilt.
    /// Runs in the parent's body pass, so describing the kept rows records
    /// their state reads in its dependency tracking.
    fileprivate func adopt(parent: HWND, scrollView: HWND, scrollState: ScrollViewState,
                           paths newPaths: [ViewPath],
                           makeRow: @escaping (Int, RenderContext) -> (HWND?, [String]?),
                           describeRow: @escaping (Int) -> [String]?,
                           lines: Win32LazyLines, spacing: Int32,
                           context newContext: Win32DeferredRenderContext) {
        isCreating = true
        SetParent(hwnd, parent)
        win32PostAppearanceActions(rows.beginGeneration(rows: newPaths), from: hwnd)
        let sameEnvironment = context.environmentSignature == newContext.environmentSignature
        self.paths = newPaths
        self.makeRow = makeRow
        self.describeRow = describeRow
        self.lines = lines
        self.spacing = spacing
        self.context = newContext
        self.scrollView = scrollView
        self.scrollState = scrollState
        scrollState.addViewportObserver(self)
        loadMeasuredHeights()

        // Where each built row's path is in the new data, in order (a
        // duplicate path takes its occurrences in turn).
        let old = built.sorted { $0.key < $1.key }.map(\.value)
        built = [:]
        let wanted = Set(old.map(\.path))
        var newIndices: [ViewPath: [Int]] = [:]
        if !wanted.isEmpty {
            for (i, path) in newPaths.enumerated() where wanted.contains(path) {
                newIndices[path, default: []].append(i)
            }
        }

        isCreating = true
        var rebuild: [Int] = []
        for row in old {
            let index = newIndices[row.path]?.isEmpty == false ? newIndices[row.path]!.removeFirst() : nil
            let kept = index.flatMap { rows.row(at: row.path, index: $0) }
            if let index, let kept, kept === row.lifecycle, !row.isThrowaway, sameEnvironment,
               let signature = row.signature, describeRow(index) == signature {
                built[index] = row
                continue
            }
            // Gone, or not the same: its windows go. Its views disappear
            // only if its path left the data (the generation tore it down)
            // or it was a throwaway; a rebuilt row keeps them appeared.
            if let rowHwnd = row.hwnd { DestroyWindow(rowHwnd) }
            if row.isThrowaway { win32PostAppearanceActions(row.lifecycle.endAppearance(), from: hwnd) }
            if let index { rebuild.append(index) }
        }
        for index in rebuild { buildRow(index) }

        // Keep the rows' windows in index order (tab order, focus restore).
        var previous: HWND?
        for index in built.keys.sorted() {
            guard let rowHwnd = built[index]?.hwnd else { continue }
            SetWindowPos(rowHwnd, previous ?? HWND(bitPattern: 0), 0, 0, 0, 0,
                         UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
            previous = rowHwnd
        }
        naturalWidth = built.values.map(\.naturalWidth).max() ?? 0
        let ys = offsets()
        totalHeight = ys[ys.count - 1]
        SetWindowPos(hwnd, nil, 0, 0, naturalSize.width, totalHeight,
                     UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
        layoutRows(ys)
        // Keep the visible rows in place: scroll by as much as they moved.
        // A new scroll view (the usual case) applies it with the offset it
        // restores; one that stayed (the stack is in a child host's body)
        // scrolls now.
        let shift = anchorShift(ys)
        if shift != 0 {
            if scrollView == anchorScrollView {
                winScrollViewShiftOffset(scrollView, by: shift)
            } else {
                scrollState.anchorShift += shift
            }
        }
        anchorScrollView = nil
        isCreating = false
    }

    // MARK: Scrolling to a row

    /// The index of the row whose element id is `id` (a `ForEach`
    /// element's), if there is one.
    func index(ofElement id: AnyHashable) -> Int? {
        paths.firstIndex(of: ViewPath([.element(id)]))
    }

    /// Where this window's top is in the scroll view's content: 0 in
    /// virtual mode (the rows' offsets are content offsets), else its
    /// place in the content window.
    private func contentTop() -> Int32 {
        guard !isVirtual, let content = scrollState?.child, IsWindow(content) else { return 0 }
        var point = POINT(x: 0, y: 0)
        MapWindowPoints(hwnd, content, &point, 1)
        return point.y
    }

    /// Scroll the enclosing ScrollView so row `index` is at the top of the
    /// visible area (or as near as the end allows), building it if it isn't
    /// built (#287 phase 3). Until the row and those above it are measured,
    /// its offset is estimated; each scroll builds and measures the rows it
    /// shows, and the next corrects the position.
    func scrollToRow(_ index: Int) {
        guard index < paths.count, let scrollState, IsWindow(scrollView) else { return }
        scrollState.requestedY = nil
        for _ in 0..<6 where !isDestroyed {
            let ys = offsets()
            let line = index / perLine
            guard line < ys.count - 1 else { return }
            let target = contentTop() + ys[line]
            let before = scrollState.scrollY
            winScrollViewScroll(scrollView, state: scrollState, to: target)
            update()
            // Done when the row is built and the scroll position no longer
            // moves (it's at the row, or clamped at the end).
            if built[index] != nil, scrollState.scrollY == before { return }
        }
    }

    /// A built row's natural size changed (its host rebuilt).
    func rowNaturalSizeChanged(_ child: HWND, to natural: WinSize) {
        guard let index = built.first(where: { $0.value.hwnd == child })?.key else { return }
        setMeasuredHeight(natural.height, at: index)
        naturalWidth = max(naturalWidth, natural.width)
        totalHeight = offsets().last ?? 0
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

/// The virtualized lazy stack at or below `root` with a row whose element
/// id is `id`, and the row's index.
func winLazyStackRow(withID id: AnyHashable, under root: HWND) -> (Win32LazyStackState, Int)? {
    var pending: [HWND] = [root]
    while let window = pending.popLast() {
        if let lazy = winLazyStackState(of: window), let index = lazy.index(ofElement: id) {
            return (lazy, index)
        }
        var child = GetWindow(window, UINT(GW_CHILD))
        while let c = child {
            pending.append(c)
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }
    return nil
}

// MARK: - List marker

/// Set by a List around rendering its lazy stack: that stack keeps its
/// scroll offset when the data changes above the visible rows, as SwiftUI's
/// List does, instead of keeping the rows in place. Render thread only.
private var win32ListStackPending = false

/// Render `body` (a List's ScrollView and lazy stack) with the marker set.
func win32RenderingListStack<R>(_ body: () -> R) -> R {
    win32ListStackPending = true
    defer { win32ListStackPending = false }
    return body()
}

/// Whether the lazy stack being created is a List's; clears the marker, so
/// stacks inside its rows aren't.
private func win32TakeListStackMarker() -> Bool {
    defer { win32ListStackPending = false }
    return win32ListStackPending
}

// MARK: - Parking across a host's full rebuild (#287 phase 3b)

/// Stacks set aside by a host's full rebuild, by their rows: the render
/// that follows adopts the one kept for its rows. Render thread only.
private var win32ParkedStacks: [ObjectIdentifier: Win32LazyStackState] = [:]

/// A hidden window the parked stacks wait under, so destroying the old tree
/// doesn't destroy them.
private var win32ParkingWindow: HWND?

private func win32ParkingParent(hInstance: HINSTANCE) -> HWND? {
    if let window = win32ParkingWindow, IsWindow(window) { return window }
    registerStackClassIfNeeded(hInstance: hInstance)
    win32ParkingWindow = CreateWindowExW(0, stackContainerClassName, nil, DWORD(WS_POPUP),
                                         0, 0, 0, 0, nil, nil, hInstance, nil)
    return win32ParkingWindow
}

/// Set aside the lazy stacks under `root` whose rows a pass keeps (not
/// those inside another stack: they go with its rows), before a host's full
/// rebuild destroys `root`. Returns them, for `win32DestroyUnadoptedLazyStacks`.
func win32ParkLazyStacks(under root: HWND, hInstance: HINSTANCE) -> [HWND] {
    var parked: [HWND] = []
    var pending: [HWND] = [root]
    while let window = pending.popLast() {
        if let lazy = winLazyStackState(of: window) {
            if !lazy.ownsRows, let parking = win32ParkingParent(hInstance: hInstance) {
                lazy.recordAnchors()
                // No viewport updates until it's adopted (SetParent moves it).
                lazy.isCreating = true
                SetParent(window, parking)
                win32ParkedStacks[ObjectIdentifier(lazy.rows)] = lazy
                parked.append(window)
            }
            continue
        }
        var child = GetWindow(window, UINT(GW_CHILD))
        while let c = child {
            pending.append(c)
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }
    return parked
}

/// Destroy the stacks `win32ParkLazyStacks` set aside that the rebuild
/// didn't adopt, as if the rebuild had destroyed them.
func win32DestroyUnadoptedLazyStacks(_ parked: [HWND]) {
    for window in parked {
        guard let lazy = winLazyStackState(of: window),
              win32ParkedStacks[ObjectIdentifier(lazy.rows)] === lazy else { continue }
        win32ParkedStacks[ObjectIdentifier(lazy.rows)] = nil
        DestroyWindow(window)
    }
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
    winCreateVirtualizedLines(items: items, contentBuilder: contentBuilder,
                              lines: .stack(alignment), spacing: spacing, in: context)
}

/// A virtualized LazyVGrid in `context`, a line of cells at a time, or nil
/// when it isn't inside a vertical ScrollView (the caller builds every cell
/// then).
func winCreateVirtualizedLazyVGrid<Data, Content: View>(
    items: [Data], contentBuilder: @escaping (Data) -> Content, columns: [GridItem],
    defaultAlignment: Alignment, spacing: Int, in context: RenderContext
) -> HWND? {
    winCreateVirtualizedLines(items: items, contentBuilder: contentBuilder,
                              lines: .grid(columns, defaultAlignment: defaultAlignment),
                              spacing: spacing, in: context)
}

private func winCreateVirtualizedLines<Data, Content: View>(
    items: [Data], contentBuilder: @escaping (Data) -> Content,
    lines: Win32LazyLines, spacing: Int, in context: RenderContext
) -> HWND? {
    guard let scrollView = winEnclosingVerticalScrollView(from: context.parent),
          let scrollState = winScrollViewState(of: scrollView) else { return nil }
    let paths = win32LazyRowPaths(items)
    let passRows = win32CurrentPassLifecycle()?.lazyRows()
    let makeRow: (Int, RenderContext) -> (HWND?, [String]?) = { index, rowContext in
        let view = contentBuilder(items[index])
        return (winRenderView(view, in: rowContext), win32RowSignature(view))
    }
    let describeRow: (Int) -> [String]? = { index in win32RowSignature(contentBuilder(items[index])) }
    let spacingPx = px(Double(resolveStackSpacing(spacing)), for: context.parent)
    let keepsVisibleRows = !win32TakeListStackMarker()

    // The stack a full rebuild of the host set aside for these rows: adopt
    // it, keeping the rows that render the same (#287 phase 3b).
    if let passRows, let parked = win32ParkedStacks.removeValue(forKey: ObjectIdentifier(passRows)) {
        if parked.canAdopt(lines) {
            parked.adopt(parent: context.parent, scrollView: scrollView, scrollState: scrollState,
                         paths: paths, makeRow: makeRow, describeRow: describeRow,
                         lines: lines, spacing: spacingPx, context: Win32DeferredRenderContext())
            markExpandWidth(parked.hwnd)
            return parked.hwnd
        }
        DestroyWindow(parked.hwnd)
    }

    registerStackClassIfNeeded(hInstance: context.hInstance)
    let hwnd = CreateWindowExW(
        0, stackContainerClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
        0, 0, 0, 0,
        context.parent, nil, context.hInstance, nil
    )!

    let rows = passRows ?? Win32LazyRows()
    win32PostAppearanceActions(rows.beginGeneration(rows: paths), from: hwnd)

    let state = Win32LazyStackState(
        hwnd: hwnd, hInstance: context.hInstance, paths: paths,
        makeRow: makeRow, describeRow: describeRow,
        rows: rows, ownsRows: passRows == nil,
        context: Win32DeferredRenderContext(), scrollView: scrollView,
        lines: lines, spacing: spacingPx
    )
    state.keepsVisibleRows = keepsVisibleRows
    let statePtr = Unmanaged.passRetained(state).toOpaque()
    SetWindowSubclass(hwnd, lazyStackProc, lazyStackSubclassID, DWORD_PTR(UInt(bitPattern: statePtr)))
    state.scrollState = scrollState
    scrollState.addViewportObserver(state)

    state.buildInitialRows()
    // Rows are laid out across the stack's width (placed by the alignment
    // unless they expand; a grid's in its columns), so the stack takes the
    // scroll content's width.
    markExpandWidth(hwnd)
    return hwnd
}
