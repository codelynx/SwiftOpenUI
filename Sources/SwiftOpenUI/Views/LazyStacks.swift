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
/// Accepted for SwiftUI source compatibility; not applied yet (the rows
/// carry their role for it: `LazyStackRow.role`).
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
///
/// A `Section` in the content is split into rows of its own (#287,
/// docs/proposals/lazy-sections-pinned-views.md): its header, its items
/// and its footer, each with its `role` and `section`.
public struct LazyStackRow: Identifiable {
    /// What the row is in its section.
    public enum Role: Equatable, Sendable {
        case item
        case sectionHeader
        case sectionFooter
    }

    public let id: AnyHashable
    public let role: Role
    /// The section the row belongs to, counted from 0 in the stack; nil
    /// outside any section.
    public let section: Int?
    fileprivate let make: () -> any View
    /// The view's type, when known without building it.
    fileprivate let viewType: (any View.Type)?

    public init(id: AnyHashable, role: Role = .item, section: Int? = nil,
                view make: @escaping () -> any View) {
        self.init(id: id, role: role, section: section, viewType: nil, view: make)
    }

    fileprivate init(id: AnyHashable, role: Role = .item, section: Int?,
                     viewType: (any View.Type)?, view make: @escaping () -> any View) {
        self.id = id
        self.role = role
        self.section = section
        self.viewType = viewType
        self.make = make
    }

    /// The id `ScrollViewProxy.scrollTo` finds the row by: a section
    /// item's own id, else `id`. The rows one view was split into share its
    /// id: the first of them is found. A `ForEach` element with other views
    /// beside the `ForEach` has a path for an id; it's found by the element's
    /// own id, as in SwiftUI.
    public var scrollID: AnyHashable {
        let whole = (id.base as? LazyRowPartID)?.row ?? id
        let element = (whole.base as? LazySectionItemID)?.element ?? whole
        if let path = element.base as? ViewPath, case .element(let last)? = path.components.last { return last }
        return element
    }

    /// The row's view, built now.
    public func view() -> AnyView {
        func wrap<V: View>(_ view: V) -> AnyView { AnyView(view) }
        return wrap(make())
    }
}

/// An item's id in a section of a lazy stack: the section's id and the
/// item's own, so two sections can each have an item with id 1.
public struct LazySectionItemID: Hashable, @unchecked Sendable {
    public let section: AnyHashable
    public let element: AnyHashable
}

/// A section's header or footer's id in a lazy stack.
public struct LazySectionPartID: Hashable, @unchecked Sendable {
    public enum Part: Hashable, Sendable { case header, footer }
    public let section: AnyHashable
    public let part: Part
}

/// The id of one of the rows that a row's views were split into: the row's
/// id, and the view's path in it.
public struct LazyRowPartID: Hashable, @unchecked Sendable {
    public let row: AnyHashable
    public let path: ViewPath
}

/// A `Section`, as a lazy stack splits it.
public protocol _LazySectionSource {
    var _lazySectionHeader: (any View)? { get }
    var _lazySectionContent: any View { get }
    var _lazySectionFooter: (any View)? { get }
}

extension Section: _LazySectionSource {
    public var _lazySectionHeader: (any View)? { headerView ?? header.map { Text($0) } }
    public var _lazySectionContent: any View { content }
    public var _lazySectionFooter: (any View)? { footerView ?? footer.map { Text($0) } }
}

/// Content that hands a lazy stack one row per element without building
/// the elements' views: a `ForEach`.
public protocol _LazyStackRowSource {
    var _lazyStackRows: [LazyStackRow] { get }
    /// When each element is a `Section` (known from the content's type,
    /// without building anything): the sections, by element id.
    var _lazyStackSections: [(id: AnyHashable, section: any _LazySectionSource)]? { get }
}

extension ForEach: _LazyStackRowSource {
    public var _lazyStackSections: [(id: AnyHashable, section: any _LazySectionSource)]? {
        guard Content.self is any _LazySectionSource.Type else { return nil }
        let content = self.content
        let id = self.id
        return data.map { item in
            (AnyHashable(item[keyPath: id]), content(item) as! any _LazySectionSource)
        }
    }

    public var _lazyStackRows: [LazyStackRow] {
        let content = self.content
        let id = self.id
        return data.map { item in
            LazyStackRow(id: AnyHashable(item[keyPath: id]), section: nil, viewType: Content.self) { content(item) }
        }
    }
}

/// The rows of a lazy stack's `content`.
///
/// A `ForEach` that is the whole content stays lazy: a row's view is built
/// only when the row is. Content with several statements is already
/// spliced into one list by the view builder, `ForEach` rows included, so
/// its elements are taken as they are, each at its path (`listElements`).
///
/// A `Section` (directly in the content, or each element of a `ForEach`
/// whose content is one) is split into its header, its items (found the
/// same way, so a `ForEach` in it stays lazy) and its footer. A section in
/// a section's content stays one row.
public func lazyStackRows(of content: any View) -> [LazyStackRow] {
    var builder = LazyStackRowBuilder()
    builder.append(content, splittingSections: true)
    return builder.rows
}

/// `rows`, with each row that is several views replaced by a row for each
/// (docs/proposals/multi-view-bodies.md): `LazyVStack { Two(); c }` has three
/// rows. A row whose view is empty is gone, and a `Section` in a custom view's
/// body, outside any other, is split into rows as one in the content is.
///
/// Call it once per render of the container, at the container's path: `bodies`
/// evaluates each split view at `.element(row.id)` below it. Whether a row is
/// several views is known from its type, so a row that is one view isn't built
/// here. `scrollTo` finds the first row of a split one by the whole one's id.
public func lazyStackRows(_ rows: [LazyStackRow], bodies: @escaping ViewBodyEvaluator) -> [LazyStackRow] {
    var isList: [ObjectIdentifier: Bool] = [:]
    func isSplit(_ row: LazyStackRow) -> Bool {
        guard let type = row.viewType else { return false }
        if let known = isList[ObjectIdentifier(type)] { return known }
        let value = isListType(type) || hasSectionBody(type)
        isList[ObjectIdentifier(type)] = value
        return value
    }

    var result: [LazyStackRow] = []
    var sectionCount = 0
    var sections: [Int: Int] = [:]
    func append(_ row: LazyStackRow, section: Int?) {
        func views() -> [(path: ViewPath, view: any View)]? {
            let view = row.make()
            if section == nil, let body = sectionInBody(of: view, bodies: bodies) { return [(ViewPath([]), body)] }
            return layoutElements(of: view, bodies: bodies)
        }
        guard isSplit(row), let views = withViewPath(ViewPath([.element(row.id)]), views) else {
            result.append(LazyStackRow(id: row.id, role: row.role, section: section, viewType: row.viewType, view: row.make))
            return
        }
        for (path, view) in views {
            let id = AnyHashable(LazyRowPartID(row: row.id, path: path))
            if section == nil, let source = view as? any _LazySectionSource {
                var builder = LazyStackRowBuilder()
                builder.appendSection(source, id: id)
                let index = sectionCount
                sectionCount += 1
                for row in builder.rows { append(row, section: index) }
            } else {
                // Not split again: its body may have been evaluated.
                result.append(LazyStackRow(id: id, role: row.role, section: section, viewType: nil) { view })
            }
        }
    }
    for row in rows {
        // Sections found in the rows before shift the numbers.
        let section = row.section.map { old -> Int in
            if let new = sections[old] { return new }
            sections[old] = sectionCount
            sectionCount += 1
            return sectionCount - 1
        }
        append(row, section: section)
    }
    return result
}

/// Whether this is a custom view whose body is one `Section`, or another such
/// view.
private func hasSectionBody(_ type: any View.Type) -> Bool {
    func body<V: View>(_: V.Type) -> any View.Type { V.Body.self }
    let next = body(type)
    return next is any _LazySectionSource.Type || (next != Never.self && next != type && hasSectionBody(next))
}

/// The `Section` that such a view's body is.
private func sectionInBody(of view: any View, bodies: ViewBodyEvaluator) -> (any View)? {
    guard hasSectionBody(type(of: view)), let body = bodies(view) else { return nil }
    return body is any _LazySectionSource ? body : sectionInBody(of: body, bodies: bodies)
}

private struct LazyStackRowBuilder {
    var rows: [LazyStackRow] = []
    var sectionCount = 0

    mutating func append(_ content: any View, splittingSections: Bool) {
        if let source = content as? any _LazyStackRowSource {
            if splittingSections, let sections = source._lazyStackSections {
                for (id, section) in sections { appendSection(section, id: id) }
            } else {
                rows += source._lazyStackRows
            }
            return
        }
        if splittingSections, let section = content as? any _LazySectionSource {
            appendSection(section, id: lazyStackRowID(ViewPath([.child(0)])))
            return
        }
        if let elements = listElements(of: content) {
            for element in elements {
                if splittingSections, let section = element.view as? any _LazySectionSource {
                    appendSection(section, id: lazyStackRowID(element.path))
                    continue
                }
                let view = element.view
                rows.append(LazyStackRow(id: lazyStackRowID(element.path), section: nil, viewType: type(of: view)) { view })
            }
            return
        }
        if content is EmptyView { return }
        rows.append(LazyStackRow(id: lazyStackRowID(ViewPath([.child(0)])), section: nil, viewType: type(of: content)) { content })
    }

    mutating func appendSection(_ section: any _LazySectionSource, id: AnyHashable) {
        let index = sectionCount
        sectionCount += 1
        if let header = section._lazySectionHeader {
            rows.append(LazyStackRow(id: LazySectionPartID(section: id, part: .header),
                                     role: .sectionHeader, section: index, viewType: type(of: header)) { header })
        }
        var items = LazyStackRowBuilder()
        items.append(section._lazySectionContent, splittingSections: false)
        for row in items.rows {
            rows.append(LazyStackRow(id: LazySectionItemID(section: id, element: row.id),
                                     role: .item, section: index, viewType: row.viewType, view: row.make))
        }
        if let footer = section._lazySectionFooter {
            rows.append(LazyStackRow(id: LazySectionPartID(section: id, part: .footer),
                                     role: .sectionFooter, section: index, viewType: type(of: footer)) { footer })
        }
    }
}

/// A `ForEach` element directly in the content keeps its element id;
/// anything else is identified by its whole path.
private func lazyStackRowID(_ path: ViewPath) -> AnyHashable {
    if path.components.count == 1, case .element(let id) = path.components[0] {
        return id
    }
    return AnyHashable(path)
}
