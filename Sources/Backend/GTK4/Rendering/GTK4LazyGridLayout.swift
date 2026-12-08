import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Lazy grid cell layout (#296)
//
// GtkGridView only takes column counts: every column is the same width, and
// a cell fills its column and its row. A lazy grid's `GridItem` sizes,
// spacing and alignment are applied around that:
// - the gaps are the grid view's CSS `border-spacing` (one column gap for
//   the whole grid);
// - each cell box lays out its view with a custom layout manager: the
//   view's slot across the column is the GridItem's size (exactly a fixed
//   width, within a flexible or adaptive range), and the view is placed in
//   the slot by the column's alignment, or the grid's. A view that expands
//   fills its slot.
// The cell box stays a GtkBox, so a row rendered again in place (#218)
// still swaps its child.

/// How a lazy grid lays out its cells.
struct GTKLazyGridLayout {
    /// The gap between items along the grid's flow, in points: between rows
    /// for a LazyVGrid, between columns for a LazyHGrid.
    let lineSpacing: Int
    /// The gap between the GridItem columns (LazyVGrid) or rows (LazyHGrid).
    let itemSpacing: Int
    /// True for a LazyHGrid: GridItems are rows, and cells flow left to right.
    let horizontal: Bool
    /// The GridItems, and whether the grid is adaptive (one GridItem's size
    /// repeated as many times as fits).
    let gridItems: [GridItem]
    let adaptiveItem: GridItem?
    /// The grid's alignment as a position across a GridItem's slot: 0 at
    /// the start, 1 centered, 2 at the end.
    let gridPosition: Int

    init(gridItems: [GridItem], gridPosition: Int, spacing: Int, horizontal: Bool) {
        self.gridItems = gridItems
        self.adaptiveItem = gridItems.first {
            if case .adaptive(let minimum, _) = $0.size { return minimum > 0 }
            return false
        }
        self.gridPosition = gridPosition
        self.horizontal = horizontal
        self.lineSpacing = resolveStackSpacing(spacing)
        // One gap for every column: the first GridItem's, or the default.
        let itemGap = gridItems.first?.spacing.map { Int($0.rounded()) } ?? stackDefaultSpacing
        self.itemSpacing = resolveStackSpacing(itemGap)
    }

    /// The GridItem cell `index` is in.
    func gridItem(at index: Int) -> GridItem {
        if let adaptiveItem { return adaptiveItem }
        guard !gridItems.isEmpty else { return GridItem() }
        return gridItems[index % gridItems.count]
    }

    /// True when every GridItem is fixed: the grid is then as wide as its
    /// columns, and placed by its alignment.
    var allFixed: Bool {
        !gridItems.isEmpty && adaptiveItem == nil && gridItems.allSatisfy {
            if case .fixed = $0.size { return true }
            return false
        }
    }

    /// `border-spacing` for the grid view: horizontal, then vertical.
    var css: String {
        let (h, v) = horizontal ? (lineSpacing, itemSpacing) : (itemSpacing, lineSpacing)
        return "border-spacing: \(h)px \(v)px;"
    }

    /// The layout for cell `index`.
    func cell(at index: Int) -> GTKLazyGridCell {
        let item = gridItem(at: index)
        let range: (Double, Double)
        switch item.size {
        case .fixed(let size): range = (size, size)
        case .flexible(let minimum, let maximum): range = (minimum, maximum)
        case .adaptive(let minimum, let maximum): range = (minimum, maximum)
        }
        // Along the GridItem's slot, its alignment, else the grid's; across
        // it (along the flow), its alignment, else centered.
        var along = gridPosition
        var across = 1
        if let alignment = item.alignment {
            let (h, v) = gtkLazyGridPositions(alignment)
            (along, across) = horizontal ? (v, h) : (h, v)
        }
        return GTKLazyGridCell(minimum: range.0, maximum: range.1,
                               along: along, across: across, horizontal: horizontal)
    }
}

/// Horizontal and vertical position of an Alignment: 0 start, 1 center, 2 end.
func gtkLazyGridPositions(_ alignment: Alignment) -> (Int, Int) {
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

/// One cell's layout: its slot's range across its GridItem, and where the
/// view goes.
final class GTKLazyGridCell {
    /// The slot's size across the GridItem: the column width (LazyVGrid)
    /// or row height (LazyHGrid), clamped to this range.
    let minimum: Double
    let maximum: Double
    /// Position across the GridItem (0 start, 1 center, 2 end) of the slot
    /// in the column, and of the view in the slot.
    let along: Int
    /// Position of the view along the flow, within the cell's row.
    let across: Int
    let horizontal: Bool

    init(minimum: Double, maximum: Double, along: Int, across: Int, horizontal: Bool) {
        self.minimum = minimum
        self.maximum = maximum
        self.along = along
        self.across = across
        self.horizontal = horizontal
    }

    /// The GridItem's axis: horizontal for a LazyVGrid's columns.
    var itemAxis: GtkOrientation { horizontal ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL }

    /// The slot's size, for a column `size` wide (or a row `size` high).
    func slot(in size: Int, minimumContent: Int) -> Int {
        let capped = maximum.isFinite ? min(Double(size), maximum) : Double(size)
        return max(minimumContent, Int(max(capped, minimum).rounded(.down)))
    }
}

/// The CSS class of a lazy grid's GtkGridView.
let gtkLazyGridCSSClass = "gtk-swift-lazy-grid"

private var lazyGridCSSDisplays = Set<ObjectIdentifier>()

/// Undo GTK's icon-grid theme inside lazy grids: it pads each cell 3 pt and
/// gives every box in a cell, the cell's view included, a 12-pt margin and
/// 8-pt spacing. A lazy grid's cells are the user's views, laid out as
/// anywhere else. The theme also paints the grid and each cell with the
/// view background; a lazy grid is transparent, as in SwiftUI and as lazy
/// stacks are, so what is behind it (a ScrollView's background) shows.
/// Below USER priority, so CSS the backend sets on a view (also USER)
/// still wins.
func gtkEnsureLazyGridCSS(_ widget: UnsafeMutablePointer<GtkWidget>) {
    let display = gtk_widget_get_display(widget)!
    let displayId = ObjectIdentifier(display as AnyObject)
    guard !lazyGridCSSDisplays.contains(displayId) else { return }
    lazyGridCSSDisplays.insert(displayId)
    let provider = gtk_css_provider_new()!
    gtk_css_provider_load_from_string(provider, """
        gridview.\(gtkLazyGridCSSClass) { background-color: transparent; }
        gridview.\(gtkLazyGridCSSClass) > child { padding: 0; background-color: transparent; }
        gridview.\(gtkLazyGridCSSClass) > child box { margin: 0; border-spacing: 0; }
        """)
    gtk_swift_add_css_provider_to_display(
        display, provider, UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    g_object_unref(gpointer(provider))
}

private let gtkLazyGridCellKey = "gtk-swift-lazy-grid-cell"

/// Give `box`, a lazy grid cell, its layout. The box keeps it until the
/// next bind.
func gtkSetLazyGridCell(_ box: UnsafeMutablePointer<GtkWidget>, _ cell: GTKLazyGridCell) {
    let gobject = UnsafeMutableRawPointer(box).assumingMemoryBound(to: GObject.self)
    if g_object_get_data(gobject, gtkLazyGridCellKey) == nil {
        let manager = gtk_swift_custom_layout_new(
            lazyGridCellRequestMode, lazyGridCellMeasure, lazyGridCellAllocate)!
        gtk_swift_widget_set_layout_manager(box, manager)
    }
    g_object_set_data_full(gobject, gtkLazyGridCellKey, Unmanaged.passRetained(cell).toOpaque()) {
        Unmanaged<GTKLazyGridCell>.fromOpaque($0!).release()
    }
    gtk_widget_queue_resize(box)
}

private func lazyGridCell(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKLazyGridCell? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let ptr = g_object_get_data(gobject, gtkLazyGridCellKey) else { return nil }
    return Unmanaged<GTKLazyGridCell>.fromOpaque(ptr).takeUnretainedValue()
}

private func measure(_ widget: UnsafeMutablePointer<GtkWidget>, _ orientation: GtkOrientation,
                     for size: gint = -1) -> (gint, gint) {
    var mn: gint = 0, nt: gint = 0
    gtk_widget_measure(widget, orientation, size, &mn, &nt, nil, nil)
    return (mn, nt)
}

/// The view's size across the GridItem in a slot `slot` wide: all of it if
/// the view expands that way, else its natural size, up to the slot.
private func extentAlongItem(_ child: UnsafeMutablePointer<GtkWidget>, cell: GTKLazyGridCell,
                             slot: Int) -> Int {
    let expands = cell.horizontal ? gtk_widget_get_vexpand(child) != 0 : gtk_widget_get_hexpand(child) != 0
    if expands { return slot }
    let (mn, nt) = measure(child, cell.itemAxis)
    return max(Int(mn), min(Int(nt), slot))
}

private let lazyGridCellRequestMode: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?
) -> GtkSizeRequestMode = { widget in
    guard let widget, let cell = lazyGridCell(widget) else { return GTK_SIZE_REQUEST_CONSTANT_SIZE }
    return cell.horizontal ? GTK_SIZE_REQUEST_WIDTH_FOR_HEIGHT : GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH
}

private let lazyGridCellMeasure: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, orientation, forSize, minOut, natOut, minBase, natBase in
    minBase?.pointee = -1
    natBase?.pointee = -1
    minOut?.pointee = 0
    natOut?.pointee = 0
    guard let box = widget, let cell = lazyGridCell(box) else { return }
    var child = gtk_widget_get_first_child(box)
    var mnAll: gint = 0, ntAll: gint = 0
    while let c = child {
        child = gtk_widget_get_next_sibling(c)
        guard gtk_widget_should_layout(c) != 0 else { continue }
        if orientation == cell.itemAxis {
            // Across the GridItem: at least the slot's minimum, naturally
            // the view's size within the range (exactly a fixed size).
            let (mn, nt) = measure(c, orientation)
            let low = max(Int(mn), Int(cell.minimum.rounded(.up)))
            var natural = max(Int(nt), Int(cell.minimum.rounded(.up)))
            if cell.maximum.isFinite { natural = min(natural, Int(cell.maximum.rounded(.down))) }
            mnAll = max(mnAll, gint(low))
            ntAll = max(ntAll, gint(max(low, natural)))
        } else {
            // Along the flow, for a slot `forSize` across: the view at the
            // size it gets in that slot.
            var extent: gint = -1
            if forSize >= 0 {
                let (itemMin, _) = measure(c, cell.itemAxis)
                extent = gint(extentAlongItem(c, cell: cell,
                                              slot: cell.slot(in: Int(forSize), minimumContent: Int(itemMin))))
            }
            let (mn, nt) = measure(c, orientation, for: extent)
            mnAll = max(mnAll, mn)
            ntAll = max(ntAll, nt)
        }
    }
    minOut?.pointee = mnAll
    natOut?.pointee = ntAll
}

private let lazyGridCellAllocate: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, height, _ in
    guard let box = widget, let cell = lazyGridCell(box) else { return }
    // Across the GridItem (`size`) and along the flow (`line`).
    let (size, line) = cell.horizontal ? (Int(height), Int(width)) : (Int(width), Int(height))
    var child = gtk_widget_get_first_child(box)
    while let c = child {
        child = gtk_widget_get_next_sibling(c)
        guard gtk_widget_should_layout(c) != 0 else { continue }
        let (itemMin, _) = measure(c, cell.itemAxis)
        let slot = cell.slot(in: size, minimumContent: Int(itemMin))
        let slotStart = (size - slot) * cell.along / 2
        let extent = extentAlongItem(c, cell: cell, slot: slot)
        let start = slotStart + (slot - extent) * cell.along / 2

        let flowAxis = cell.horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL
        let flowExpands = cell.horizontal ? gtk_widget_get_hexpand(c) != 0 : gtk_widget_get_vexpand(c) != 0
        let (flowMin, flowNat) = measure(c, flowAxis, for: gint(extent))
        let flowExtent = flowExpands ? line : max(Int(flowMin), min(Int(flowNat), line))
        let flowStart = (line - flowExtent) * cell.across / 2

        if cell.horizontal {
            gtk_swift_allocate_child(c, gint(flowStart), gint(start), gint(flowExtent), gint(extent), -1)
        } else {
            gtk_swift_allocate_child(c, gint(start), gint(flowStart), gint(extent), gint(flowExtent), -1)
        }
    }
}
