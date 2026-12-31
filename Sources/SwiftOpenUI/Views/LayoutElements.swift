// MARK: - The views a container lays out
//
// `listElements(of:)` splits one level of list content. A container lays out
// every view, however the lists are nested, styled or modified:
// `HStack { ForEach(items) { a; b } }` puts every a and b side by side.

/// A style modifier that, over list content or a `GridRow` in a container,
/// applies to each view: `HStack { Group { a; b }.bold() }` puts a and b
/// side by side.
///
/// `listElements(of:)` leaves these on the list as one unit, since every
/// view gets the style either way (docs/proposals/modifier-distribution.md).
/// But the list would then be one child of the container, in a box of its
/// own.
public protocol _DistributableStyleView {
    /// The styled content.
    var _styledContent: any View { get }
    /// This style, with the same parameters, around `child`.
    func _styled(_ child: any View) -> any View
}

/// The views `view` contributes to a container, each at its own path; nil
/// when it's a single view. Lists inside lists are split too, and a modifier
/// or a style over a list, any number of them, applies to each view.
///
/// A `GridRow` outside a Grid acts like a Group, so its cells join the
/// container (#261). A Grid passes `keepingRows: true` to get its rows whole,
/// and each row's cells from `gridRowCells(of:)`.
public func layoutElements(
    of view: any View, keepingRows: Bool = false
) -> [(path: ViewPath, view: any View)]? {
    if let modifier = distributableModifier(view) {
        return layoutElements(of: modifier.content, keepingRows: keepingRows)?
            .map { ($0.path, modifier.apply($0.view)) }
    }
    return (keepingRows ? listElements(of: view) : stackElements(of: view))
        .map { splittingLists($0, keepingRows: keepingRows) }
}

/// The cells of a Grid's child, each at its own path, when it's a `GridRow`;
/// nil for any other view, which is one cell spanning every column (#261).
/// A modifier or a style on the row applies to each cell, as in SwiftUI:
/// `GridRow { a; b }.padding()` is still a row of two cells.
///
/// A cell that spans columns is always a `GridCellSpanProvider`, also with
/// modifiers outside its `.gridCellColumns(_:)`.
public func gridRowCells(of view: any View) -> [(path: ViewPath, view: any View)]? {
    modifiedRowCells(of: view)?.map { cell in
        let span = gridColumnSpan(of: cell.view)
        guard span > 1, !(cell.view is any GridCellSpanProvider) else { return cell }
        func spanning<C: View>(_ c: C) -> any View { c.gridCellColumns(span) }
        return (cell.path, spanning(cell.view))
    }
}

/// `elements`, with each one that is a list replaced by its views.
private func splittingLists(
    _ elements: [(path: ViewPath, view: any View)], keepingRows: Bool
) -> [(path: ViewPath, view: any View)] {
    elements.flatMap { element in
        layoutElements(of: element.view, keepingRows: keepingRows)?
            .map { (element.path + $0.path, $0.view) } ?? [element]
    }
}

private func modifiedRowCells(of view: any View) -> [(path: ViewPath, view: any View)]? {
    if let modifier = distributableModifier(view) {
        return modifiedRowCells(of: modifier.content)?.map { ($0.path, modifier.apply($0.view)) }
    }
    guard isGridRow(view) else { return nil }
    return splittingLists(identifiedChildren(of: view), keepingRows: true)
}

/// The columns a cell spans, by a `.gridCellColumns(_:)` under its modifiers.
private func gridColumnSpan(of cell: any View) -> Int {
    if let modifier = distributableModifier(cell) { return gridColumnSpan(of: modifier.content) }
    return (cell as? any GridCellSpanProvider)?.gridColumnSpan ?? 1
}

/// The content and the effect of a modifier that applies to each view of a
/// list. An `if` around a modified view isn't one: `as?` looks through the
/// Optional, so lists are ruled out first.
private func distributableModifier(
    _ view: any View
) -> (content: any View, apply: (any View) -> any View)? {
    if view is any TransparentMultiChildView { return nil }
    if let modifier = view as? any _DistributableModifierView {
        return (modifier._distributableContent, { modifier._applied(to: $0) })
    }
    if let style = view as? any _DistributableStyleView {
        return (style._styledContent, { style._styled($0) })
    }
    return nil
}

// MARK: - Styles

extension ForegroundColorView: _DistributableStyleView {
    public var _styledContent: any View { content }
    public func _styled(_ child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.foregroundColor(color) }
        return wrap(child)
    }
}

extension FontModifiedView: _DistributableStyleView {
    public var _styledContent: any View { content }
    public func _styled(_ child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.font(font) }
        return wrap(child)
    }
}

extension BoldView: _DistributableStyleView {
    public var _styledContent: any View { content }
    public func _styled(_ child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.bold() }
        return wrap(child)
    }
}

extension ItalicView: _DistributableStyleView {
    public var _styledContent: any View { content }
    public func _styled(_ child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.italic() }
        return wrap(child)
    }
}

extension FontWeightView: _DistributableStyleView {
    public var _styledContent: any View { content }
    public func _styled(_ child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.fontWeight(weight) }
        return wrap(child)
    }
}
