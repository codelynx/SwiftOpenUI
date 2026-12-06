/// A row of cells within a Grid. Each child becomes one cell.
/// Use `.gridCellColumns(n)` on a child to span multiple columns.
public struct GridRow<Content: View>: View, MultiChildView {
    public typealias Body = Never

    public let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// The row's cells: each statement of its body, or the body itself when
    /// it is a single view. A single view is one cell, with its modifiers
    /// (#194): reflecting over its stored properties found no cell for
    /// `GridRow { Text("only") }`, and only the inner view for
    /// `GridRow { Text("a").padding() }`.
    public var children: [any View] {
        if let multi = content as? MultiChildView {
            return multi.children
        }
        // A modifier over a list applies to each element (#5).
        if let elements = listElements(of: content) {
            return elements.map(\.view)
        }
        return [content]
    }

    public var body: Never { fatalError("GridRow is a primitive view") }
}

// MARK: - Grid cell column span

/// Protocol to mark views that carry grid cell span metadata.
public protocol GridCellSpanProvider {
    var gridColumnSpan: Int { get }
}

/// A wrapper that carries column span metadata for Grid layout.
public struct GridCellSpanView<Content: View>: View, GridCellSpanProvider {
    public typealias Body = Never

    public let content: Content
    public let gridColumnSpan: Int

    public var body: Never { fatalError("GridCellSpanView is a primitive view") }
}

extension View {
    /// When inside a GridRow, this cell spans the given number of columns.
    public func gridCellColumns(_ count: Int) -> GridCellSpanView<Self> {
        GridCellSpanView(content: self, gridColumnSpan: max(1, count))
    }
}
