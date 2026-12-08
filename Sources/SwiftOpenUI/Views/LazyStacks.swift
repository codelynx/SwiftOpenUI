/// A lazy vertical list that only renders visible items.
/// Unlike VStack (which renders all children upfront), LazyVStack
/// creates widgets on demand as items scroll into view.
///
/// Create it as in SwiftUI, `LazyVStack(alignment:spacing:pinnedViews:)
/// { ForEach(...) { ... } }`, or with the data directly,
/// `LazyVStack(data) { item in ... }`. The SwiftUI form is a stack of
/// `LazyStackRow`s (#296): each `ForEach` element is a row, built only
/// when a backend asks for it.
public struct LazyVStack<Data, Content: View>: View {
    public typealias Body = Never

    public let items: [Data]
    public let contentBuilder: (Data) -> Content
    /// How rows narrower than the stack are placed across it.
    public private(set) var alignment: HorizontalAlignment = .center
    /// The space between rows: `stackDefaultSpacing` for the platform's
    /// default, as in a VStack. 0 with the data initializer.
    public private(set) var spacing: Int = 0
    /// Accepted for SwiftUI source compatibility; headers and footers
    /// don't stay pinned yet.
    public private(set) var pinnedViews: PinnedScrollableViews = []

    public var body: Never { fatalError("LazyVStack is a primitive view") }
}

extension LazyVStack where Data: Identifiable {
    public init(_ data: [Data], @ViewBuilder content: @escaping (Data) -> Content) {
        self.items = data
        self.contentBuilder = content
    }
}

extension LazyVStack {
    public init(_ data: [Data], @ViewBuilder content: @escaping (Data) -> Content) {
        self.items = data
        self.contentBuilder = content
    }
}

extension LazyVStack where Data == LazyStackRow, Content == AnyView {
    /// SwiftUI's initializer. Each `ForEach` element in `content` is a
    /// row, and each other view a row of its own.
    public init<Rows: View>(
        alignment: HorizontalAlignment = .center,
        spacing: Int = stackDefaultSpacing,
        pinnedViews: PinnedScrollableViews = [],
        @ViewBuilder content: () -> Rows
    ) {
        self.items = lazyStackRows(of: content())
        self.contentBuilder = { $0.view() }
        self.alignment = alignment
        self.spacing = spacing
        self.pinnedViews = pinnedViews
    }
}

/// A lazy horizontal list that only renders visible items.
/// Same as LazyVStack but with horizontal orientation.
public struct LazyHStack<Data, Content: View>: View {
    public typealias Body = Never

    public let items: [Data]
    public let contentBuilder: (Data) -> Content
    /// How items shorter than the stack are placed across it.
    public private(set) var alignment: VerticalAlignment = .center
    /// The space between items: `stackDefaultSpacing` for the platform's
    /// default, as in an HStack. 0 with the data initializer.
    public private(set) var spacing: Int = 0
    /// Accepted for SwiftUI source compatibility; headers and footers
    /// don't stay pinned yet.
    public private(set) var pinnedViews: PinnedScrollableViews = []

    public var body: Never { fatalError("LazyHStack is a primitive view") }
}

extension LazyHStack where Data: Identifiable {
    public init(_ data: [Data], @ViewBuilder content: @escaping (Data) -> Content) {
        self.items = data
        self.contentBuilder = content
    }
}

extension LazyHStack {
    public init(_ data: [Data], @ViewBuilder content: @escaping (Data) -> Content) {
        self.items = data
        self.contentBuilder = content
    }
}

extension LazyHStack where Data == LazyStackRow, Content == AnyView {
    /// SwiftUI's initializer. Each `ForEach` element in `content` is an
    /// item, and each other view an item of its own.
    public init<Rows: View>(
        alignment: VerticalAlignment = .center,
        spacing: Int = stackDefaultSpacing,
        pinnedViews: PinnedScrollableViews = [],
        @ViewBuilder content: () -> Rows
    ) {
        self.items = lazyStackRows(of: content())
        self.contentBuilder = { $0.view() }
        self.alignment = alignment
        self.spacing = spacing
        self.pinnedViews = pinnedViews
    }
}

/// Which parts of a lazy stack's sections stay pinned while scrolling.
/// Accepted for SwiftUI source compatibility; not applied yet.
public struct PinnedScrollableViews: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let sectionHeaders = PinnedScrollableViews(rawValue: 1 << 0)
    public static let sectionFooters = PinnedScrollableViews(rawValue: 1 << 1)
}

// MARK: - Rows from view-builder content (#296)

/// One row of a lazy stack created with SwiftUI's initializer: its
/// identity, and how to build its view when a backend shows it.
///
/// A `ForEach` element's id is the element's id, as with the data
/// initializer, so its row keeps its state across renders the same way.
/// Another view's id is its path in the content (`ViewPath`).
public struct LazyStackRow: Identifiable {
    public let id: AnyHashable
    private let make: () -> any View

    public init(id: AnyHashable, view make: @escaping () -> any View) {
        self.id = id
        self.make = make
    }

    /// The row's view, built now.
    public func view() -> AnyView {
        func wrap<V: View>(_ view: V) -> AnyView { AnyView(view) }
        return wrap(make())
    }
}

/// Content that hands a lazy stack one row per element without building
/// the elements' views: a `ForEach`.
public protocol _LazyStackRowSource {
    var _lazyStackRows: [LazyStackRow] { get }
}

extension ForEach: _LazyStackRowSource {
    public var _lazyStackRows: [LazyStackRow] {
        let content = self.content
        let id = self.id
        return data.map { item in
            LazyStackRow(id: AnyHashable(item[keyPath: id])) { content(item) }
        }
    }
}

/// The rows of a lazy stack's `content`.
///
/// A `ForEach` that is the whole content stays lazy: a row's view is built
/// only when the row is. Content with several statements is already
/// spliced into one list by the view builder, `ForEach` rows included, so
/// its elements are taken as they are, each at its path (`listElements`).
public func lazyStackRows(of content: any View) -> [LazyStackRow] {
    if let source = content as? any _LazyStackRowSource {
        return source._lazyStackRows
    }
    if let elements = listElements(of: content) {
        return elements.map { element in
            let view = element.view
            return LazyStackRow(id: lazyStackRowID(element.path)) { view }
        }
    }
    if content is EmptyView { return [] }
    return [LazyStackRow(id: lazyStackRowID(ViewPath([.child(0)]))) { content }]
}

/// A `ForEach` element directly in the content keeps its element id;
/// anything else is identified by its whole path.
private func lazyStackRowID(_ path: ViewPath) -> AnyHashable {
    if path.components.count == 1, case .element(let id) = path.components[0] {
        return id
    }
    return AnyHashable(path)
}
