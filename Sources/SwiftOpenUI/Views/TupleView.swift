/// Protocol for views that provide multiple children.
/// Parent containers (VStack, HStack) use this to enumerate children
/// individually rather than treating the view as a single opaque child.
public protocol MultiChildView {
    var children: [any View] { get }
}

/// Marker for transparent child aggregators that may be flattened by
/// ViewBuilder accumulation without changing layout semantics.
public protocol TransparentMultiChildView: MultiChildView, PrimitiveView {}

/// A flat child-list container used by ViewBuilder incremental accumulation.
public struct ViewList: View, TransparentMultiChildView {
    public typealias Body = Never

    public let children: [any View]

    /// Each child's path below this list, parallel to `children`. The
    /// builder records which statement, branch and `ForEach` element each
    /// spliced child came from (see `identifiedChildren(of:)`).
    public let childPaths: [ViewPath]

    /// How many builder statements produced this list, when the builder
    /// made it; nil for a list built from an array.
    let statementCount: Int?

    public init(_ children: [any View]) {
        self.children = children
        self.childPaths = children.indices.map { ViewPath([.child($0)]) }
        self.statementCount = nil
    }

    init(identified: [(path: ViewPath, view: any View)], statementCount: Int) {
        self.children = identified.map(\.view)
        self.childPaths = identified.map(\.path)
        self.statementCount = statementCount
    }

    public var body: Never { fatalError("ViewList is a primitive view") }
}

/// A view that holds a variadic number of child views.
public struct TupleView<each Content: View>: View, TransparentMultiChildView {
    public typealias Body = Never

    public let value: (repeat each Content)

    public init(_ value: (repeat each Content)) {
        self.value = value
    }

    public init(_ value: repeat each Content) {
        self.value = (repeat each value)
    }

    public var body: Never { fatalError("TupleView is a primitive view") }

    public var children: [any View] {
        var result: [any View] = []
        repeat result.append(each value)
        return result
    }
}
