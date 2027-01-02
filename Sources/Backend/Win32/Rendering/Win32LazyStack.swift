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

/// A lazy container's items as it shows them. Its SwiftUI form's rows
/// (`LazyStackRow`s) with each row that is several views split into a row
/// for each (docs/proposals/multi-view-bodies.md): `List { Two() }` has two
/// rows. Call it once per render of the container, at its path, in the
/// host's pass: the split views' bodies are evaluated here, their state
/// adopted by the host being built, which a change rebuilds. A row that is
/// one view isn't built here. With the data initializer, each item stays
/// one row.
func win32ShownLazyItems<Data>(_ items: [Data]) -> [Data] {
    guard let rows = items as? [LazyStackRow] else { return items }
    return win32TrackOwnReads { lazyStackRows(rows, bodies: win32Body) } as! [Data]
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
    /// Whether the rows are enabled: false under `.disabled` (#619).
    var isEnabled: Bool { environment.isEnabled }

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
/// Values the rows don't need rebuilding for: a kept row takes a changed
/// line limit, truncation or alignment from the modifier around, and a color
/// from the windows above it; a row built later, from the environment (#699).
private let win32UnsignedEnvironmentKeys: Set<ObjectIdentifier> = [
    ObjectIdentifier(Win32TextLayoutAroundKey.self), ObjectIdentifier(Win32ColorAroundKey.self),
]

func win32EnvironmentSignature(_ environment: EnvironmentValues) -> String {
    var parts: [String] = []
    for child in Mirror(reflecting: environment).children {
        guard let entries = child.value as? [ObjectIdentifier: Any] else {
            parts.append("\(child.label ?? "") \(String(reflecting: child.value))")
            continue
        }
        for key in entries.keys.sorted() where !win32UnsignedEnvironmentKeys.contains(key) {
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

/// How a virtualized lazy container places its items: in lines along its
/// axis (down a vertical one, across a horizontal one), each line's items
/// in tracks across the lines.
enum Win32LazyLines {
    /// A LazyVStack or LazyHStack: one item per line, placed by the
    /// alignment across the full cross length.
    case stack(Alignment)
    /// A LazyVGrid (a line of cells, one per column) or a LazyHGrid (one
    /// per row): the tracks laid out across the lines as an eager grid's
    /// (`win32GridTracks`).
    case grid([GridItem], defaultAlignment: Alignment)
}

/// How a grid's item sits in its lines when the grid has sections (#287,
/// docs/proposals/lazy-sections-pinned-views.md): an item shares a line with
/// the items next to it in its section; a section's header or footer takes
/// a line of its own, across every track.
struct Win32LazyRowPlacement {
    let spansLine: Bool
    let section: Int?
}

/// Which items are in which line.
struct Win32LazyLineTable {
    let perLine: Int
    let itemCount: Int
    /// Each line's first index, then the item count; nil when every line
    /// but the last is full (`index / perLine`).
    let starts: [Int]?
    let lineOfIndex: [Int]?

    /// `itemCount` items, `perLine` a line, the lines broken at sections
    /// by `placements` (nil: no sections).
    init(perLine: Int, itemCount: Int, placements: [Win32LazyRowPlacement]?) {
        self.perLine = perLine
        self.itemCount = itemCount
        guard let placements, perLine > 1, placements.count == itemCount else {
            starts = nil
            lineOfIndex = nil
            return
        }
        var s: [Int] = []
        var lineOf = [Int](repeating: 0, count: itemCount)
        var inLine = 0
        for (i, placement) in placements.enumerated() {
            let breaks: Bool
            if i == 0 {
                breaks = true
            } else {
                let previous = placements[i - 1]
                breaks = placement.spansLine || previous.spansLine || inLine == perLine
                    || placement.section != previous.section
            }
            if breaks {
                s.append(i)
                inLine = 0
            }
            lineOf[i] = s.count - 1
            inLine += 1
        }
        s.append(itemCount)
        starts = s
        lineOfIndex = lineOf
    }

    var count: Int { starts.map { $0.count - 1 } ?? (itemCount + perLine - 1) / perLine }
    func line(of index: Int) -> Int { lineOfIndex?[index] ?? index / perLine }
    func range(of line: Int) -> Range<Int> {
        if let starts { return starts[line]..<starts[line + 1] }
        return line * perLine..<min((line + 1) * perLine, itemCount)
    }
}

/// Where `items` sit in a grid's lines, when they are `LazyStackRow`s with
/// sections; nil otherwise.
func win32LazyRowPlacements<Data>(_ items: [Data]) -> [Win32LazyRowPlacement]? {
    let rows = items.compactMap { $0 as? LazyStackRow }
    guard rows.count == items.count, rows.contains(where: { $0.section != nil }) else { return nil }
    return rows.map { Win32LazyRowPlacement(spansLine: $0.role != .item, section: $0.section) }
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
    /// Its natural length across the lines.
    let naturalCross: Int32
    /// Its natural length along the axis; it's measured at the width it
    /// gets, taller when text in it wraps (#342).
    var naturalMain: Int32 = 0
    /// Where its line was last laid out along the axis.
    var offset: Int32 = 0

    init(hwnd: HWND?, lifecycle: Win32Lifecycle, path: ViewPath, signature: [String]?,
         isThrowaway: Bool, naturalCross: Int32) {
        self.hwnd = hwnd
        self.lifecycle = lifecycle
        self.path = path
        self.signature = signature
        self.isThrowaway = isThrowaway
        self.naturalCross = naturalCross
    }
}

/// A virtualized lazy stack's or grid's window state.
///
/// The geometry works along the stack's axis (main: a vertical stack's
/// heights and y; a horizontal one's widths and x) and across it (cross);
/// it turns them into x and y only where it meets windows. The names say
/// "height" and "row" for the main length and an item, as in the vertical
/// case.
final class Win32LazyStackState: Win32ViewportObserver {
    let hwnd: HWND
    /// The axis its lines go along (#287).
    private(set) var axis: Axis
    private var isVertical: Bool { axis == .vertical }
    /// A size's length along the axis.
    private func main(_ size: WinSize) -> Int32 { isVertical ? size.height : size.width }
    /// A size's length across the axis.
    private func cross(_ size: WinSize) -> Int32 { isVertical ? size.width : size.height }
    private func size(main: Int32, cross: Int32) -> WinSize {
        isVertical ? WinSize(width: cross, height: main) : WinSize(width: main, height: cross)
    }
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
    /// The enclosing ScrollView's window, scrolling along the axis.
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
        return isVertical
            ? scrollState.requestedY ?? scrollState.scrollY
            : scrollState.requestedX ?? scrollState.scrollX
    }

    private var built: [Int: Win32LazyBuiltRow] = [:]
    /// The longest row (cell) across the axis built so far.
    private var naturalCross: Int32 = 0
    private var totalLength: Int32 = 0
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
    /// A List's stack (the only one that doesn't keep its visible rows).
    var isListStack: Bool { !keepsVisibleRows }
    /// Recorded when parked: the built rows from the top of the visible
    /// area down, by path, at their content y then; and the scroll view
    /// they were in.
    private var anchors: [(path: ViewPath, y: Int32)] = []
    private var anchorScrollView: HWND?
    private var trimScheduled = false

    /// Its size: along the axis, the lines' total; across it, its rows' longest (a grid's: its natural tracks').
    var naturalSize: WinSize {
        switch lines {
        case .stack:
            return size(main: totalLength, cross: naturalCross)
        case .grid:
            let natural = tracks(across: 0).last.map { $0.offset + $0.length } ?? 0
            return size(main: totalLength, cross: natural)
        }
    }

    /// The indices of the rows built now.
    var builtIndices: [Int] { built.keys.sorted() }

    fileprivate init(hwnd: HWND, hInstance: HINSTANCE, paths: [ViewPath],
                     makeRow: @escaping (Int, RenderContext) -> (HWND?, [String]?),
                     describeRow: @escaping (Int) -> [String]?,
                     rows: Win32LazyRows, ownsRows: Bool,
                     context: Win32DeferredRenderContext, scrollView: HWND,
                     lines: Win32LazyLines, spacing: Int32, axis: Axis,
                     placements: [Win32LazyRowPlacement]?) {
        self.hwnd = hwnd
        self.axis = axis
        self.placements = placements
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
        cachedLineTable = nil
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
    /// Where a grid's sections break its lines; nil without sections.
    private var placements: [Win32LazyRowPlacement]?
    private var cachedLineTable: Win32LazyLineTable?

    /// The lines at the current cross length.
    private func lineTable() -> Win32LazyLineTable {
        let perLine = self.perLine
        if let cached = cachedLineTable, cached.perLine == perLine, cached.itemCount == paths.count {
            return cached
        }
        let table = Win32LazyLineTable(perLine: perLine, itemCount: paths.count, placements: placements)
        cachedLineTable = table
        return table
    }

    /// Whether row `index` takes its line alone, across every track.
    private func spansLine(_ index: Int) -> Bool {
        guard let placements, index < placements.count else { return false }
        return placements[index].spansLine
    }
    /// The space between lines, in pixels (#296).
    private var spacing: Int32

    // MARK: Geometry

    /// The window's length across the axis.
    private var crossExtent: Int32 {
        var client = RECT()
        GetClientRect(hwnd, &client)
        return cross(WinSize(width: client.right - client.left, height: client.bottom - client.top))
    }

    /// The tracks across `width` px (0: before the stack is sized, the
    /// natural ones): a stack's one, the full cross length; a grid's
    /// columns (a LazyHGrid's rows).
    private func tracks(across width: Int32) -> [Win32GridTrack] {
        switch lines {
        case .stack(let alignment):
            return [Win32GridTrack(offset: 0, length: width > 0 ? width : naturalCross,
                                   alignment: alignment)]
        case .grid(let items, _):
            return win32GridTracks(items, available: width > 0 ? width : nil, natural: naturalCross,
                                   px: { [hwnd] in px($0, for: hwnd) })
        }
    }

    /// Items per line at the current width.
    private var perLine: Int { max(tracks(across: crossExtent).count, 1) }

    /// The height used for rows not measured: the average measured height,
    /// or 44 pt before any row is measured.
    private func estimatedHeight() -> Int32 {
        guard measuredCount > 0 else { return px(44, for: hwnd) }
        return Int32(max(1, measuredSum / measuredCount))
    }

    /// Line `line`'s height in `table`: its tallest
    /// measured item's, or the estimate when none is measured.
    private func lineHeight(_ line: Int, in table: Win32LazyLineTable, estimate: Int32) -> Int32 {
        var height: Int32?
        for i in table.range(of: line) {
            if let h = measured[i] { height = max(height ?? 0, h) }
        }
        return height ?? estimate
    }

    /// Each line's top, plus the total height at the end. The spacing goes
    /// between lines, not after the last. Cached until a height or the
    /// items per line change, so a scroll step that builds nothing doesn't
    /// walk every row.
    private func offsets() -> [Int32] {
        let table = lineTable()
        let perLine = table.perLine
        if let cached = cachedOffsets, cached.perLine == perLine { return cached.ys }
        let estimate = estimatedHeight()
        let count = table.count
        var ys = [Int32](repeating: 0, count: count + 1)
        var y: Int32 = 0
        for line in 0..<count {
            if line > 0 { y += spacing }
            ys[line] = y
            y += lineHeight(line, in: table, estimate: estimate)
        }
        ys[count] = y
        cachedOffsets = (perLine, ys)
        return ys
    }

    /// The scroll view's visible area along the axis in content
    /// coordinates (the rows' offsets; "top" is its start), or nil before
    /// the scroll view is laid out.
    private func visibleRange() -> (top: Int32, bottom: Int32)? {
        guard IsWindow(scrollView) else { return nil }
        var rect = RECT()
        GetClientRect(scrollView, &rect)
        guard main(WinSize(width: rect.right - rect.left, height: rect.bottom - rect.top)) > 0 else { return nil }
        withUnsafeMutablePointer(to: &rect) { ptr in
            ptr.withMemoryRebound(to: POINT.self, capacity: 2) { points in
                _ = MapWindowPoints(scrollView, hwnd, points, 2)
            }
        }
        let origin = contentOrigin
        return isVertical
            ? (rect.top + origin, rect.bottom + origin)
            : (rect.left + origin, rect.right + origin)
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
        guard last > first else { return 0..<0 }
        let table = lineTable()
        return table.range(of: first).lowerBound..<table.range(of: last - 1).upperBound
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
            // Nothing past the root window's length can be visible yet;
            // the first viewport update adds the overscan.
            var limit = main(WinSize(width: rootRect.right - rootRect.left,
                                     height: rootRect.bottom - rootRect.top))
            if limit <= 0 { limit = px(600, for: hwnd) }
            var y: Int32 = 0
            var line = 0
            while line < lineTable().count, y < limit {
                for i in lineTable().range(of: line) { buildRow(i) }
                y += lineHeight(line, in: lineTable(), estimate: 0)
                line += 1
            }
        }
        let ys = offsets()
        totalLength = ys[ys.count - 1]
        SetWindowPos(hwnd, nil, 0, 0, naturalSize.width, naturalSize.height,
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
        var naturalMain: Int32 = 0
        if let rowHwnd {
            // What the views above set when they were created reaches a
            // row built later too (#619). Colors are looked up when they
            // paint; under .disabled, every row is disabled here, as the
            // rows built with the stack were: also one a kept stack builds
            // again when only a host below the .disabled rebuilds. (Rows
            // built while .disabled renders are disabled again after it;
            // that is harmless.)
            if !context.isEnabled { win32DisableLateRow(rowHwnd) }
            let size = windowSize(of: rowHwnd)
            width = cross(size)
            naturalMain = main(size)
            // A grid's header doesn't widen its natural tracks.
            if !spansLine(index) { naturalCross = max(naturalCross, width) }
            // Keep the rows' windows in index order (tab order, and the
            // order focus restore counts controls in).
            let previous = built.filter { $0.key < index && $0.value.hwnd != nil }.max { $0.key < $1.key }
            SetWindowPos(rowHwnd, previous?.value.hwnd, 0, 0, 0, 0,
                         UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
        } else {
            setMeasuredHeight(0, at: index)
        }
        let row = Win32LazyBuiltRow(hwnd: rowHwnd, lifecycle: lifecycle, path: path,
                                    signature: signature, isThrowaway: kept == nil,
                                    naturalCross: width)
        row.naturalMain = naturalMain
        built[index] = row
        if rowHwnd != nil { setMeasuredHeight(measuredMain(index, row), at: index) }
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
        let anchor = built.filter { $0.value.hwnd != nil && $0.value.offset + (measured[$0.key] ?? 0) > visible.top }
            .min { $0.key < $1.key }
        let anchorIndex = anchor?.key
        let anchorY = anchor?.value.offset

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
        if newTotal != totalLength {
            totalLength = newTotal
            winPropagateNaturalSize(of: hwnd, to: naturalSize)
        }
        if let anchorIndex, let anchorY, let row = built[anchorIndex], row.offset != anchorY {
            winScrollViewShiftOffset(scrollView, by: row.offset - anchorY, along: axis)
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
    /// their natural cross length, placed by the alignment. In a grid, a
    /// cell shorter than its line is placed by the alignment too, or fills
    /// the line if it expands.
    fileprivate func layoutRows(_ ys: [Int32]? = nil) {
        let ys = ys ?? offsets()
        let cross = crossExtent
        let tracks = self.tracks(across: cross)
        let perLine = max(tracks.count, 1)
        let table = lineTable()
        // A section's header or footer: one track across them all.
        let spanning = Win32GridTrack(offset: 0, length: cross > 0 ? cross : self.cross(naturalSize),
                                      alignment: nil)
        let estimate = estimatedHeight()
        let origin = contentOrigin
        let defaultAlignment: Alignment
        switch lines {
        case .stack(let alignment): defaultAlignment = alignment
        case .grid(_, let alignment): defaultAlignment = alignment
        }
        var frames: [(hwnd: HWND, x: Int32, y: Int32, width: Int32, height: Int32)] = []
        frames.reserveCapacity(built.count)
        for (index, row) in built {
            let line = table.line(of: index)
            guard line < ys.count - 1 else { continue }
            row.offset = ys[line]
            guard let rowHwnd = row.hwnd else { continue }
            let track = spansLine(index) ? spanning : tracks[(index - table.range(of: line).lowerBound) % perLine]
            let lineH = lineHeight(line, in: table, estimate: estimate)
            let natural = measured[index] ?? 0
            let expandsMain = isVertical ? shouldExpandHeight(rowHwnd) : shouldExpandWidth(rowHwnd)
            let expandsCross = isVertical ? shouldExpandWidth(rowHwnd) : shouldExpandHeight(rowHwnd)
            let mainLength = expandsMain && perLine > 1 ? lineH : min(natural, lineH)
            let crossLength = expandsCross ? track.length : min(row.naturalCross, track.length)
            let fractions = win32AlignmentFractions(track.alignment ?? defaultAlignment)
            let crossPos = track.offset + (track.length - crossLength) * (isVertical ? fractions.x : fractions.y) / 2
            let mainPos = ys[line] - origin + (lineH - mainLength) * (isVertical ? fractions.y : fractions.x) / 2
            frames.append(isVertical
                ? (rowHwnd, crossPos, mainPos, crossLength, mainLength)
                : (rowHwnd, mainPos, crossPos, mainLength, crossLength))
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
        let table = lineTable()
        for index in built.keys.sorted() {
            let line = table.line(of: index)
            guard line < ys.count - 1, ys[line + 1] > visible.top else { continue }
            anchors.append((paths[index], ys[line]))
        }
    }

    /// How far the recorded rows moved in the new data: the first one
    /// still built, its new offset less its old one.
    private func anchorShift(_ ys: [Int32]) -> Int32 {
        defer { anchors = [] }
        let table = lineTable()
        for anchor in anchors {
            guard let index = built.first(where: { $0.value.path == anchor.path })?.key,
                  table.line(of: index) < ys.count - 1 else { continue }
            return ys[table.line(of: index)] - anchor.y
        }
        return 0
    }

    /// Whether this stack lays its items out as `lines` along `axis`
    /// would: a stack adopts a stack, a grid a grid, along the same axis.
    fileprivate func canAdopt(_ lines: Win32LazyLines, axis: Axis) -> Bool {
        guard axis == self.axis else { return false }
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
                           placements: [Win32LazyRowPlacement]?,
                           context newContext: Win32DeferredRenderContext) {
        isCreating = true
        SetParent(hwnd, parent)
        win32PostAppearanceActions(rows.beginGeneration(rows: newPaths), from: hwnd)
        let sameEnvironment = context.environmentSignature == newContext.environmentSignature
        // .disabled turned off: the stack window was disabled with its
        // rows (#619). Turned on, .disabled disables it again after this
        // render.
        if newContext.isEnabled { EnableWindow(hwnd, true) }
        self.paths = newPaths
        self.makeRow = makeRow
        self.describeRow = describeRow
        self.lines = lines
        self.spacing = spacing
        self.placements = placements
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
        naturalCross = built.filter { !spansLine($0.key) }.map(\.value.naturalCross).max() ?? 0
        let ys = offsets()
        totalLength = ys[ys.count - 1]
        SetWindowPos(hwnd, nil, 0, 0, naturalSize.width, naturalSize.height,
                     UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
        layoutRows(ys)
        // Keep the visible rows in place: scroll by as much as they moved.
        // A new scroll view (the usual case) applies it with the offset it
        // restores; one that stayed (the stack is in a child host's body)
        // scrolls now.
        let shift = anchorShift(ys)
        if shift != 0 {
            if scrollView == anchorScrollView {
                winScrollViewShiftOffset(scrollView, by: shift, along: axis)
            } else if isVertical {
                scrollState.anchorShift += shift
            } else {
                scrollState.anchorShiftX += shift
            }
        }
        anchorScrollView = nil
        isCreating = false
    }

    // MARK: Scrolling to a row

    /// The index of the row whose element id is `id` (a `ForEach`
    /// element's), if there is one.
    func index(ofElement id: AnyHashable) -> Int? {
        if let index = paths.firstIndex(of: ViewPath([.element(id)])) { return index }
        // A row's id wraps the element's: in a section's item id, in a split
        // row's id (the first of the rows a row's views were split into is
        // found by the whole row's id), and for a ForEach beside other
        // views, in a path ending in the element's id. Unwrapped in any
        // order they are nested: a split row in a section is a split row
        // around a section item around a path.
        return paths.firstIndex { path in
            guard path.components.count == 1, case .element(var element) = path.components[0] else { return false }
            while true {
                if element == id { return true }
                if let part = element.base as? LazyRowPartID {
                    element = part.row
                } else if let item = element.base as? LazySectionItemID {
                    element = item.element
                } else if let inner = element.base as? ViewPath, case .element(let last)? = inner.components.last {
                    return last == id
                } else {
                    return false
                }
            }
        }
    }

    /// Where this window's start along the axis is in the scroll view's
    /// content: 0 in virtual mode (the rows' offsets are content offsets),
    /// else its place in the content window.
    private func contentTop() -> Int32 {
        guard !isVirtual, let content = scrollState?.child, IsWindow(content) else { return 0 }
        // By where layout put it: tall or wide content can shift or clamp
        // it on screen (#292, #435).
        guard let state = scrollState,
              let offset = win32LogicalOffset(of: hwnd, in: content, state: state) else { return 0 }
        return isVertical ? offset.y : offset.x
    }

    /// The scroll view's position along the axis.
    private func scrollPosition(_ state: ScrollViewState) -> Int32 {
        isVertical ? state.scrollY : state.scrollX
    }

    /// Scroll the enclosing ScrollView to row `index`, by `anchor` (#704:
    /// `win32ScrollOffset`), building it if it isn't built (#287 phase 3).
    /// Until the row and those above it are measured, its offset is
    /// estimated; each scroll builds and measures the rows it shows, and the
    /// next corrects the position.
    func scrollToRow(_ index: Int, anchor: UnitPoint? = nil) {
        guard index < paths.count, let scrollState, IsWindow(scrollView) else { return }
        if isVertical { scrollState.requestedY = nil } else { scrollState.requestedX = nil }
        // Without an anchor, how little to move is from where it was.
        let start = scrollPosition(scrollState)
        let part = anchor.map { Double(isVertical ? $0.y : $0.x) }
        for _ in 0..<6 where !isDestroyed {
            let ys = offsets()
            let line = lineTable().line(of: index)
            guard line < ys.count - 1 else { return }
            let length = ys[line + 1] - ys[line] - (line + 1 < ys.count - 1 ? spacing : 0)
            var area = RECT()
            GetClientRect(scrollView, &area)
            let view = main(WinSize(width: area.right - area.left, height: area.bottom - area.top))
            let target = win32ScrollOffset(start: contentTop() + ys[line], length: length,
                                           view: view, current: start, anchor: part)
            let before = scrollPosition(scrollState)
            if isVertical {
                winScrollViewScroll(scrollView, state: scrollState, to: target)
            } else {
                winScrollViewScrollX(scrollView, state: scrollState, to: target)
            }
            update()
            // Done when the row is built and the scroll position no longer
            // moves (it's at the row, or clamped at the end).
            if built[index] != nil, scrollPosition(scrollState) == before { return }
        }
    }

    /// A built row's length along the axis: in a vertical stack or grid,
    /// its height at the width it gets, so text in it wraps (#342).
    private func measuredMain(_ index: Int, _ row: Win32LazyBuiltRow) -> Int32 {
        guard isVertical, let rowHwnd = row.hwnd else { return row.naturalMain }
        let cross = crossExtent
        guard cross > 0 else { return row.naturalMain }
        let trackLength: Int32
        if spansLine(index) {
            trackLength = cross
        } else {
            let tracks = self.tracks(across: cross)
            let table = lineTable()
            let perLine = max(tracks.count, 1)
            trackLength = tracks[(index - table.range(of: table.line(of: index)).lowerBound) % perLine].length
        }
        let width = shouldExpandWidth(rowHwnd) ? trackLength : min(row.naturalCross, trackLength)
        return win32HeightForWidth(rowHwnd, width, natural: (row.naturalCross, row.naturalMain))
    }

    /// The width it was last measured at.
    private var measuredCross: Int32 = 0

    /// When the stack's width changed, measure its built rows again at
    /// their new widths (#342).
    fileprivate func remeasureIfCrossChanged() {
        guard isVertical, !isCreating else { return }
        let cross = crossExtent
        guard cross > 0, cross != measuredCross else { return }
        measuredCross = cross
        for (index, row) in built where row.hwnd != nil {
            setMeasuredHeight(measuredMain(index, row), at: index)
        }
    }

    /// A built row's natural size changed (its host rebuilt).
    func rowNaturalSizeChanged(_ child: HWND, to natural: WinSize) {
        guard let index = built.first(where: { $0.value.hwnd == child })?.key,
              let row = built[index] else { return }
        row.naturalMain = main(natural)
        setMeasuredHeight(measuredMain(index, row), at: index)
        if !spansLine(index) { naturalCross = max(naturalCross, cross(natural)) }
        totalLength = offsets().last ?? 0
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
            state.remeasureIfCrossChanged()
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

/// Whether `hwnd` is in a row of a List: below a List's lazy stack. What a
/// row opens isn't: a pushed page goes to its NavigationStack, a sheet or a
/// window is a window of its own. A lifted layer counts where its
/// placeholder is.
func win32IsInListRow(_ hwnd: HWND) -> Bool {
    var window = win32LiftedLayer(lifted: hwnd)?.placeholder ?? GetParent(hwnd)
    while let w = window {
        if let stack = winLazyStackState(of: w), stack.isListStack { return true }
        window = win32LiftedLayer(lifted: w)?.placeholder ?? GetParent(w)
    }
    return false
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
/// along `axis`. (Not by its scroll bar style: Windows clears that while
/// the bar is hidden.)
private func winEnclosingScrollView(from hwnd: HWND, along axis: Axis) -> HWND? {
    var current: HWND? = hwnd
    while let window = current {
        if let state = winScrollViewState(of: window) {
            let scrolls = axis == .vertical ? state.scrollsVertically : state.scrollsHorizontally
            return scrolls ? window : nil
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
                              lines: .stack(win32GridAlignment(alignment)), spacing: spacing,
                              axis: .vertical, in: context)
}

/// A virtualized LazyHStack in `context`, or nil when it isn't inside a
/// horizontal ScrollView (the caller builds every item then).
func winCreateVirtualizedLazyHStack<Data, Content: View>(
    items: [Data], contentBuilder: @escaping (Data) -> Content,
    alignment: VerticalAlignment = .center, spacing: Int = 0, in context: RenderContext
) -> HWND? {
    winCreateVirtualizedLines(items: items, contentBuilder: contentBuilder,
                              lines: .stack(win32GridAlignment(alignment)), spacing: spacing,
                              axis: .horizontal, in: context)
}

/// A virtualized LazyHGrid in `context`, a column of cells at a time, or
/// nil when it isn't inside a horizontal ScrollView (the caller builds
/// every cell then).
func winCreateVirtualizedLazyHGrid<Data, Content: View>(
    items: [Data], contentBuilder: @escaping (Data) -> Content, rows: [GridItem],
    defaultAlignment: Alignment, spacing: Int, in context: RenderContext
) -> HWND? {
    winCreateVirtualizedLines(items: items, contentBuilder: contentBuilder,
                              lines: .grid(rows, defaultAlignment: defaultAlignment),
                              spacing: spacing, axis: .horizontal, in: context)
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
                              spacing: spacing, axis: .vertical, in: context)
}

private func winCreateVirtualizedLines<Data, Content: View>(
    items: [Data], contentBuilder: @escaping (Data) -> Content,
    lines: Win32LazyLines, spacing: Int, axis: Axis, in context: RenderContext
) -> HWND? {
    guard let scrollView = winEnclosingScrollView(from: context.parent, along: axis),
          let scrollState = winScrollViewState(of: scrollView) else { return nil }
    let paths = win32TrackOwnReads { win32LazyRowPaths(items) }
    let passRows = win32CurrentPassLifecycle()?.lazyRows()
    // A row's content closure is the owner's code, so its reads are the
    // owner's. The row's views render outside that scope, so a child host
    // in a row tracks itself, and follows its model even while the stack
    // keeps the row across a rebuild of the owner (#472).
    let makeRow: (Int, RenderContext) -> (HWND?, [String]?) = { index, rowContext in
        let (view, signature) = win32TrackOwnReads { () -> (Content, [String]?) in
            let view = contentBuilder(items[index])
            return (view, win32RowSignature(view))
        }
        // A row that split a custom view into its body's views
        // (multi-view-bodies.md) wires that view's state to the owner, and
        // the owner's rebuild must build the row again to show it: no
        // signature, so the stack doesn't keep it. Its state stays in the
        // row's lifecycle.
        let splits = win32SplitViewCount
        let rowHwnd = winRenderView(view, in: rowContext)
        // A row built on scroll, inside a gesture around the stack.
        if let rowHwnd { win32InheritPointerSubclasses(into: rowHwnd, from: rowContext.parent) }
        return (rowHwnd, win32SplitViewCount == splits ? signature : nil)
    }
    let describeRow: (Int) -> [String]? = { index in
        win32TrackOwnReads { win32RowSignature(contentBuilder(items[index])) }
    }
    let spacingPx = px(Double(resolveStackSpacing(spacing)), for: context.parent)
    let keepsVisibleRows = !win32TakeListStackMarker()
    // A grid with sections breaks its lines at them.
    let placements: [Win32LazyRowPlacement]? = {
        guard case .grid = lines else { return nil }
        return win32TrackOwnReads { win32LazyRowPlacements(items) }
    }()

    // The stack a full rebuild of the host set aside for these rows: adopt
    // it, keeping the rows that render the same (#287 phase 3b).
    if let passRows, let parked = win32ParkedStacks.removeValue(forKey: ObjectIdentifier(passRows)) {
        if parked.canAdopt(lines, axis: axis) {
            parked.adopt(parent: context.parent, scrollView: scrollView, scrollState: scrollState,
                         paths: paths, makeRow: makeRow, describeRow: describeRow,
                         lines: lines, spacing: spacingPx, placements: placements,
                         context: Win32DeferredRenderContext())
            if axis == .vertical { markExpandWidth(parked.hwnd) } else { markExpandHeight(parked.hwnd) }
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
        lines: lines, spacing: spacingPx, axis: axis, placements: placements
    )
    state.keepsVisibleRows = keepsVisibleRows
    let statePtr = Unmanaged.passRetained(state).toOpaque()
    SetWindowSubclass(hwnd, lazyStackProc, lazyStackSubclassID, DWORD_PTR(UInt(bitPattern: statePtr)))
    state.scrollState = scrollState
    scrollState.addViewportObserver(state)

    state.buildInitialRows()
    // Rows are laid out across the stack (placed by the alignment unless
    // they expand; a grid's in its tracks), so the stack takes the scroll
    // content's cross length: a LazyVStack its width, a LazyHStack its
    // height, as in SwiftUI.
    if axis == .vertical { markExpandWidth(hwnd) } else { markExpandHeight(hwnd) }
    return hwnd
}
