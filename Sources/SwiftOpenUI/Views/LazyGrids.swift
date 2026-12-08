/// Describes a single column (LazyVGrid) or row (LazyHGrid) in a lazy grid,
/// as in SwiftUI (#296).
///
/// Backends lay grids out by the number of items and, on GTK4, the
/// adaptive minimum (`computeLazyGridConfiguration`). A fixed size, a
/// flexible range, `spacing` and `alignment` are kept but not applied yet;
/// see the parity matrix.
public struct GridItem {
    public enum Size {
        /// A column of exactly this width (a row of this height).
        case fixed(Double)
        /// A column that takes its share of the space, within the range.
        case flexible(minimum: Double = 10, maximum: Double = .infinity)
        /// As many columns as fit in this item's place, each within the range.
        case adaptive(minimum: Double, maximum: Double = .infinity)
    }

    public var size: Size
    /// The space after this item, to the next one; nil for the default.
    public var spacing: Double?
    /// Where a cell smaller than its place in this item goes.
    public var alignment: Alignment?

    public init(_ size: Size = .flexible(), spacing: Double? = nil, alignment: Alignment? = nil) {
        self.size = size
        self.spacing = spacing
        self.alignment = alignment
    }
}

/// A lazy vertical grid that only renders visible items.
///
/// Create it as in SwiftUI, `LazyVGrid(columns:alignment:spacing:pinnedViews:)
/// { ForEach(...) { ... } }`, or with the data directly,
/// `LazyVGrid(columns:data:) { item in ... }`. The SwiftUI form is a grid
/// of `LazyStackRow`s: each `ForEach` element is a cell, built only when a
/// backend asks for it (#296).
public struct LazyVGrid<Data, Content: View>: View {
    public typealias Body = Never

    public let items: [Data]
    public let contentBuilder: (Data) -> Content
    public let gridItems: [GridItem]
    /// Where the grid is placed across the space it's given. Kept; not
    /// applied yet.
    public private(set) var alignment: HorizontalAlignment = .center
    /// The space between rows: `stackDefaultSpacing` for the default.
    /// Kept; not applied yet.
    public private(set) var spacing: Int = stackDefaultSpacing
    /// Accepted for SwiftUI source compatibility; not applied.
    public private(set) var pinnedViews: PinnedScrollableViews = []

    public var body: Never { fatalError("LazyVGrid is a primitive view") }
}

extension LazyVGrid {
    /// Create with explicit GridItem columns.
    public init(columns: [GridItem], data: [Data],
                @ViewBuilder content: @escaping (Data) -> Content) {
        self.gridItems = columns
        self.items = data
        self.contentBuilder = content
    }

    /// Create with a column count: that many flexible columns.
    public init(columns: Int, data: [Data],
                @ViewBuilder content: @escaping (Data) -> Content) {
        self.gridItems = Array(repeating: GridItem(.flexible()), count: max(1, columns))
        self.items = data
        self.contentBuilder = content
    }
}

extension LazyVGrid where Data == LazyStackRow, Content == AnyView {
    /// SwiftUI's initializer. Each `ForEach` element in `content` is a
    /// cell, and each other view a cell of its own.
    public init<Cells: View>(
        columns: [GridItem],
        alignment: HorizontalAlignment = .center,
        spacing: Int = stackDefaultSpacing,
        pinnedViews: PinnedScrollableViews = [],
        @ViewBuilder content: () -> Cells
    ) {
        self.gridItems = columns
        self.items = lazyStackRows(of: content())
        self.contentBuilder = { $0.view() }
        self.alignment = alignment
        self.spacing = spacing
        self.pinnedViews = pinnedViews
    }
}

/// A lazy horizontal grid that only renders visible items.
///
/// Create it as in SwiftUI, `LazyHGrid(rows:alignment:spacing:pinnedViews:)
/// { ForEach(...) { ... } }`, or with the data directly,
/// `LazyHGrid(rows:data:) { item in ... }`.
public struct LazyHGrid<Data, Content: View>: View {
    public typealias Body = Never

    public let items: [Data]
    public let contentBuilder: (Data) -> Content
    public let gridItems: [GridItem]
    /// Where the grid is placed across the space it's given. Kept; not
    /// applied yet.
    public private(set) var alignment: VerticalAlignment = .center
    /// The space between columns: `stackDefaultSpacing` for the default.
    /// Kept; not applied yet.
    public private(set) var spacing: Int = stackDefaultSpacing
    /// Accepted for SwiftUI source compatibility; not applied.
    public private(set) var pinnedViews: PinnedScrollableViews = []

    public var body: Never { fatalError("LazyHGrid is a primitive view") }
}

extension LazyHGrid {
    /// Create with explicit GridItem rows.
    public init(rows: [GridItem], data: [Data],
                @ViewBuilder content: @escaping (Data) -> Content) {
        self.gridItems = rows
        self.items = data
        self.contentBuilder = content
    }

    /// Create with a row count: that many flexible rows.
    public init(rows: Int, data: [Data],
                @ViewBuilder content: @escaping (Data) -> Content) {
        self.gridItems = Array(repeating: GridItem(.flexible()), count: max(1, rows))
        self.items = data
        self.contentBuilder = content
    }
}

extension LazyHGrid where Data == LazyStackRow, Content == AnyView {
    /// SwiftUI's initializer. Each `ForEach` element in `content` is a
    /// cell, and each other view a cell of its own.
    public init<Cells: View>(
        rows: [GridItem],
        alignment: VerticalAlignment = .center,
        spacing: Int = stackDefaultSpacing,
        pinnedViews: PinnedScrollableViews = [],
        @ViewBuilder content: () -> Cells
    ) {
        self.gridItems = rows
        self.items = lazyStackRows(of: content())
        self.contentBuilder = { $0.view() }
        self.alignment = alignment
        self.spacing = spacing
        self.pinnedViews = pinnedViews
    }
}
