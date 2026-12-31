/// A multi-child view's children with each one's path below it: the same
/// views, in the same order, as `children`.
///
/// `children` flattens structure: the builder splices `if` branches and
/// `ForEach` rows into one list, so a child's index shifts when a sibling
/// above it is shown or hidden. The paths keep that structure (see
/// `ViewPathComponent`), so a backend that renders each child inside
/// `withViewPath(path)` gives it an identity that is stable across renders.
public func identifiedChildren(of view: any View) -> [(path: ViewPath, view: any View)] {
    if let provider = view as? any _IdentifiedChildrenProvider {
        return provider._identifiedChildren
    }
    // A distributable modifier over a list: its modified elements (#5).
    if view is any _DistributableModifierView, let elements = listElements(of: view) {
        return elements
    }
    guard let multi = view as? any MultiChildView else { return [] }
    return multi.children.enumerated().map { (ViewPath([.child($0.offset)]), $0.element) }
}

/// Views whose children carry more structure than their index.
public protocol _IdentifiedChildrenProvider {
    var _identifiedChildren: [(path: ViewPath, view: any View)] { get }
}

/// A branch's children as `activeBranchChildren` splices them, each under
/// the branch component.
private func branchChildren(_ view: any View, branch: Int) -> [(path: ViewPath, view: any View)] {
    let prefix = ViewPath([.branch(branch)])
    guard let elements = listElements(of: view) else { return [(prefix, view)] }
    return elements.map { (prefix + $0.path, $0.view) }
}

extension ViewList: _IdentifiedChildrenProvider {
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        Array(zip(childPaths, children))
    }
}

extension TupleView: _IdentifiedChildrenProvider {
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        children.enumerated().map { (ViewPath([.child($0.offset)]), $0.element) }
    }
}

extension ForEach: _IdentifiedChildrenProvider {
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        data.map { (ViewPath([.element(AnyHashable($0[keyPath: id]))]), content($0) as any View) }
    }
}

extension _ConditionalView: _IdentifiedChildrenProvider {
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        switch self {
        case .trueContent(let view): return branchChildren(view, branch: 0)
        case .falseContent(let view): return branchChildren(view, branch: 1)
        }
    }
}

extension Optional: _IdentifiedChildrenProvider where Wrapped: View {
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        switch self {
        case .some(let view): return branchChildren(view, branch: 0)
        case .none: return []
        }
    }
}

extension Group: _IdentifiedChildrenProvider {
    /// As `children`: the content's children when it has several, else
    /// the content itself.
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        // List content's elements, a loose GridRow's cells; any other view,
        // a stack included, is the one child (#311).
        stackElements(of: content) ?? [(ViewPath([.child(0)]), content)]
    }
}

extension GridRow: _IdentifiedChildrenProvider {
    /// As `children`, the row's cells: list content's elements, each at its
    /// own path, so a cell's state follows its `ForEach` element and isn't
    /// shifted by an `if` before it; else the content itself.
    public var _identifiedChildren: [(path: ViewPath, view: any View)] {
        listElements(of: content) ?? [(ViewPath([.child(0)]), content)]
    }
}
