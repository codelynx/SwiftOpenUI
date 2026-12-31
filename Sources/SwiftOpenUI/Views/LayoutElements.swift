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
    associatedtype Content: View
    /// The styled content.
    var _styledContent: any View { get }
    /// This style, with the same parameters, around `child`.
    func _styled(_ child: any View) -> any View
}

/// Evaluates the body of a custom view, for a backend: with the view's state
/// restored, and its reads tracked for the host being built. Nil for a view
/// that the backend draws itself, which is one view whatever its body is.
///
/// Called at the view's path, once for each view that is split.
public typealias ViewBodyEvaluator = (any View) -> (any View)?

/// The views `view` contributes to a container, each at its own path; nil
/// when it's a single view. Lists inside lists are split too, and a modifier
/// or a style over a list, any number of them, applies to each view.
///
/// With `bodies`, a custom view whose body is a list contributes its body's
/// views (docs/proposals/multi-view-bodies.md): `HStack { Two(); c }` lays out
/// three views. It then has no widget, and no host, of its own, so call this
/// once per render and use the result. When this returns nil, no body was
/// evaluated.
///
/// A `GridRow` outside a Grid acts like a Group, so its cells join the
/// container (#261). A Grid passes `keepingRows: true` to get its rows whole,
/// and each row's cells from `gridRowCells(of:)`.
public func layoutElements(
    of view: any View, keepingRows: Bool = false, bodies: ViewBodyEvaluator? = nil
) -> [(path: ViewPath, view: any View)]? {
    if let bodies, !(view is any TransparentMultiChildView) {
        if view is EmptyView { return [] }
        if let wrapped = wrappedView(view) {
            return layoutElements(of: wrapped, keepingRows: keepingRows, bodies: bodies)
        }
        if isCustomView(view) {
            guard isListType(type(of: view)), let body = bodies(view) else { return nil }
            return layoutElements(of: body, keepingRows: keepingRows, bodies: bodies) ?? [(ViewPath([]), body)]
        }
    }
    if let modifier = distributableModifier(view) {
        return layoutElements(of: modifier.content, keepingRows: keepingRows, bodies: bodies)?
            .map { ($0.path, modifier.apply($0.view)) }
    }
    return (keepingRows ? listElements(of: view) : stackElements(of: view))
        .map { splittingLists($0, keepingRows: keepingRows, bodies: bodies) }
}

/// The cells of a Grid's child, each at its own path, when it's a `GridRow`;
/// nil for any other view, which is one cell spanning every column (#261).
/// A modifier or a style on the row applies to each cell, as in SwiftUI:
/// `GridRow { a; b }.padding()` is still a row of two cells.
///
/// `bodies` splits custom views in the row, as in `layoutElements(of:)`.
///
/// A cell that spans columns is always a `GridCellSpanProvider`, also with
/// modifiers outside its `.gridCellColumns(_:)`.
public func gridRowCells(
    of view: any View, bodies: ViewBodyEvaluator? = nil
) -> [(path: ViewPath, view: any View)]? {
    modifiedRowCells(of: view, bodies: bodies)?.map { cell in
        let span = gridColumnSpan(of: cell.view)
        guard span > 1, !(cell.view is any GridCellSpanProvider) else { return cell }
        func spanning<C: View>(_ c: C) -> any View { c.gridCellColumns(span) }
        return (cell.path, spanning(cell.view))
    }
}

/// `elements`, with each one that is a list replaced by its views.
private func splittingLists(
    _ elements: [(path: ViewPath, view: any View)], keepingRows: Bool, bodies: ViewBodyEvaluator?
) -> [(path: ViewPath, view: any View)] {
    func views(of view: any View) -> [(path: ViewPath, view: any View)]? {
        layoutElements(of: view, keepingRows: keepingRows, bodies: bodies)
    }
    return elements.flatMap { element in
        // A body is evaluated at its view's path, where its state is kept.
        (bodies == nil ? views(of: element.view) : withViewPath(element.path) { views(of: element.view) })?
            .map { (element.path + $0.path, $0.view) } ?? [element]
    }
}

private func modifiedRowCells(of view: any View, bodies: ViewBodyEvaluator?) -> [(path: ViewPath, view: any View)]? {
    if bodies != nil, let wrapped = wrappedView(view) { return modifiedRowCells(of: wrapped, bodies: bodies) }
    if let modifier = distributableModifier(view) {
        return modifiedRowCells(of: modifier.content, bodies: bodies)?.map { ($0.path, modifier.apply($0.view)) }
    }
    guard isGridRow(view) else { return nil }
    return splittingLists(identifiedChildren(of: view), keepingRows: true, bodies: bodies)
}

// MARK: - Custom views whose body is a list

/// What an `AnyView`, or the `content` of a custom modifier, stands for. Not
/// of an `if`: `as?` looks through the Optional, which has a path of its own.
private func wrappedView(_ view: any View) -> (any View)? {
    if view is any TransparentMultiChildView { return nil }
    if let any = view as? AnyView { return any.wrapped }
    return (view as? any _ViewModifierContentType)?._wrappedView
}

/// Whether `view` is made of its body: a custom view, or one with a custom
/// modifier, whose body runs once however many views it modifies. Not a style
/// that has a body for backends that don't draw it.
private func isCustomView(_ view: any View) -> Bool {
    if view is any _DistributableStyleView { return false }
    func hasBody<V: View>(_: V) -> Bool { V.Body.self != Never.self }
    return hasBody(view)
}

/// Whether a view of this type contributes a list of views, however many it
/// is now. By its type, so that a long List needn't evaluate its rows to
/// count them. An `AnyView` in a body can be anything, so it counts as one.
///
/// `contentIsList`: whether the `content` of the custom modifier whose body
/// this is stands for a list.
private func isListType(
    _ type: any View.Type, contentIsList: Bool = false, visited: Set<ObjectIdentifier> = []
) -> Bool {
    if type == AnyView.self || type == EmptyView.self || type is any _GridRowMarker.Type { return true }
    if type is any _ViewModifierContentType.Type { return contentIsList }
    if visited.contains(ObjectIdentifier(type)) { return false }
    let visited = visited.union([ObjectIdentifier(type)])
    func isList(_ type: any View.Type) -> Bool {
        isListType(type, contentIsList: contentIsList, visited: visited)
    }
    if let conditional = type as? any _ConditionalViewType.Type {
        // One view either way: one view.
        return conditional._branchTypes.contains(where: isList)
    }
    if let group = type as? any _GroupType.Type { return isList(group._contentType) }
    if type is any TransparentMultiChildView.Type { return true }
    if let modified = type as? any _ModifiedContentType.Type {
        return isListType(modified._modifierBodyType, contentIsList: isList(modified._contentType), visited: visited)
    }
    if let modifier = type as? any _DistributableModifierView.Type { return isList(contentType(modifier)) }
    if let style = type as? any _DistributableStyleView.Type { return isList(contentType(style)) }
    func bodyType<V: View>(_: V.Type) -> any View.Type { V.Body.self }
    let body = bodyType(type)
    return body != Never.self && isList(body)
}

private func contentType<M: _DistributableModifierView>(_: M.Type) -> any View.Type { M.Content.self }
private func contentType<M: _DistributableStyleView>(_: M.Type) -> any View.Type { M.Content.self }

private protocol _ConditionalViewType { static var _branchTypes: [any View.Type] { get } }
extension _ConditionalView: _ConditionalViewType {
    fileprivate static var _branchTypes: [any View.Type] { [TrueContent.self, FalseContent.self] }
}

private protocol _GroupType { static var _contentType: any View.Type { get } }
extension Group: _GroupType { fileprivate static var _contentType: any View.Type { Content.self } }

private protocol _ModifiedContentType {
    static var _contentType: any View.Type { get }
    static var _modifierBodyType: any View.Type { get }
}
extension ModifiedContent: _ModifiedContentType {
    fileprivate static var _contentType: any View.Type { Content.self }
    fileprivate static var _modifierBodyType: any View.Type { Modifier.Body.self }
}

private protocol _ViewModifierContentType { var _wrappedView: any View { get } }
extension _ViewModifierContent: _ViewModifierContentType {
    fileprivate var _wrappedView: any View { wrapped.wrapped }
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
