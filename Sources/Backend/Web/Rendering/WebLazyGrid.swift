import JavaScriptKit
import SwiftOpenUI

// Lazy grids on Web (#296): a CSS grid whose tracks along the GridItem axis
// (LazyVGrid's columns, LazyHGrid's rows) come from the GridItems, as in
// SwiftUI. Web grids aren't virtualized: every cell is built.

/// The tracks a lazy grid's GridItems make along their axis.
struct WebLazyGridTracks: Equatable {
    /// `grid-template-columns` (LazyVGrid) or `grid-template-rows` (LazyHGrid).
    var template: String
    /// The gap between those tracks.
    var gap: Double
    /// The grid line each GridItem starts at, when spacer tracks carry
    /// differing spacings; nil when cells are placed automatically.
    var lines: [Int]?
}

/// A CSS track for one GridItem size.
func webGridTrackSize(_ size: GridItem.Size) -> String {
    func maximum(_ value: Double) -> String { value.isFinite ? webCSSLength(value) : "1fr" }
    switch size {
    case .fixed(let length):
        return webCSSLength(length)
    case .flexible(let minimum, let max):
        return "minmax(\(webCSSLength(minimum)), \(maximum(max)))"
    case .adaptive(let minimum, let max):
        return "repeat(auto-fill, minmax(\(webCSSLength(minimum)), \(maximum(max))))"
    }
}

/// The space after `item`, to the next one: SwiftUI's default when nil.
func webGridItemSpacing(_ item: GridItem) -> Double {
    item.spacing ?? Double(resolveStackSpacing(stackDefaultSpacing))
}

private func isAdaptive(_ item: GridItem) -> Bool {
    if case .adaptive = item.size { return true }
    return false
}

/// The tracks for `items`: one per item (an adaptive item as many as fit),
/// each item's spacing after it. Equal spacings are the gap; differing ones
/// are spacer tracks between the items' tracks. An adaptive item's spacing
/// is also the space between the columns it makes, so with one, its
/// spacing is the gap.
func webLazyGridTracks(_ items: [GridItem]) -> WebLazyGridTracks {
    let items = items.isEmpty ? [GridItem()] : items
    let sizes = items.map { webGridTrackSize($0.size) }
    if let adaptive = items.first(where: isAdaptive) {
        return WebLazyGridTracks(template: sizes.joined(separator: " "),
                                 gap: webGridItemSpacing(adaptive), lines: nil)
    }
    let gaps = items.dropLast().map(webGridItemSpacing)
    if Set(gaps).count <= 1 {
        return WebLazyGridTracks(template: sizes.joined(separator: " "), gap: gaps.first ?? 0, lines: nil)
    }
    var tracks: [String] = []
    var lines: [Int] = []
    for (index, size) in sizes.enumerated() {
        lines.append(tracks.count + 1)
        tracks.append(size)
        if index < gaps.count { tracks.append(webCSSLength(gaps[index])) }
    }
    return WebLazyGridTracks(template: tracks.joined(separator: " "), gap: 0, lines: lines)
}

/// The GridItem whose track holds the cell at `index`, if it's known: the
/// cell's place along the items, or the one adaptive item. With an adaptive
/// item among others, the cell's track isn't known.
func webGridItemIndex(ofCell index: Int, in items: [GridItem]) -> Int? {
    guard !items.isEmpty else { return nil }
    if items.contains(where: isAdaptive) { return items.count == 1 ? 0 : nil }
    return index % items.count
}

/// The style of a lazy grid's container. `itemAxis` is the axis the
/// GridItems' tracks run across (horizontal: LazyVGrid's columns);
/// `lineSpacing` is the grid's spacing between the lines of cells.
func webLazyGridStyle(itemAxis: Axis, tracks: WebLazyGridTracks, lineSpacing: Int,
                      cellAlignment: Alignment) -> String {
    let placement = webZStackPlacement(cellAlignment)
    let gap = webCSSLength(tracks.gap)
    let line = webCSSLength(Double(lineSpacing))
    if itemAxis == .horizontal {
        // Fixed columns narrower than the grid sit in its middle.
        return "display: grid; grid-template-columns: \(tracks.template); column-gap: \(gap); "
            + "row-gap: \(line); justify-content: center; "
            + "justify-items: \(placement.justify); align-items: \(placement.align);"
    }
    return "display: grid; grid-auto-flow: column; grid-template-rows: \(tracks.template); "
        + "row-gap: \(gap); column-gap: \(line); align-content: center; "
        + "justify-items: \(placement.justify); align-items: \(placement.align);"
}

/// Build a lazy grid's element: its cells, each at its item's path, placed
/// in their GridItem's track and aligned by its alignment; a cell that
/// expands fills its slot. The grid takes the whole space offered across
/// the GridItem axis, as SwiftUI's does.
private func webMakeLazyGrid<Data, Content: View>(
    itemAxis: Axis, gridItems: [GridItem], lineSpacing: Int, cellAlignment: Alignment,
    items: [Data], contentBuilder: (Data) -> Content
) -> JSValue {
    let tracks = webLazyGridTracks(gridItems)
    let div = document.createElement("div")
    div.style = .string(webLazyGridStyle(itemAxis: itemAxis, tracks: tracks,
                                         lineSpacing: lineSpacing, cellAlignment: cellAlignment))
    var index = 0
    webRenderLazyItems(items, contentBuilder) { cell in
        if let item = webGridItemIndex(ofCell: index, in: gridItems) {
            if let line = tracks.lines?[item] {
                _ = cell.style.setProperty(itemAxis == .horizontal ? "grid-column" : "grid-row", "\(line)")
            }
            if let alignment = gridItems[item].alignment {
                let placement = webZStackPlacement(alignment)
                _ = cell.style.setProperty("justify-self", placement.justify)
                _ = cell.style.setProperty("align-self", placement.align)
            }
        }
        let expands = webFlexAxes(fromAttribute: cell.getAttribute(webFlexAttribute).string)
        if expands.contains(.horizontal) { _ = cell.style.setProperty("justify-self", "stretch") }
        if expands.contains(.vertical) { _ = cell.style.setProperty("align-self", "stretch") }
        _ = div.appendChild(cell)
        index += 1
    }
    webSetFlexAxes(div, itemAxis)
    return div
}

extension LazyVGrid: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webMakeLazyGrid(itemAxis: .horizontal, gridItems: gridItems,
                        lineSpacing: resolveStackSpacing(spacing),
                        cellAlignment: webAlignment(alignment),
                        items: items, contentBuilder: contentBuilder)
    }
}

extension LazyHGrid: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webMakeLazyGrid(itemAxis: .vertical, gridItems: gridItems,
                        lineSpacing: resolveStackSpacing(spacing),
                        cellAlignment: webAlignment(alignment),
                        items: items, contentBuilder: contentBuilder)
    }
}

/// A grid's cell alignment along one axis, centered along the other.
func webAlignment(_ horizontal: HorizontalAlignment) -> Alignment {
    switch horizontal {
    case .leading: return .leading
    case .trailing: return .trailing
    default: return .center
    }
}

func webAlignment(_ vertical: VerticalAlignment) -> Alignment {
    switch vertical {
    case .top: return .top
    case .bottom: return .bottom
    default: return .center
    }
}
