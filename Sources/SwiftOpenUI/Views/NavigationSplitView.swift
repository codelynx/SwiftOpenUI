/// A two- or three-column navigation layout with sidebar and detail panes.
///
/// Two-column:
/// ```swift
/// NavigationSplitView {
///     List { ... }  // sidebar
/// } detail: {
///     Text("Select an item")  // detail
/// }
/// ```
///
/// Three-column:
/// ```swift
/// NavigationSplitView {
///     List { ... }  // sidebar
/// } content: {
///     List { ... }  // content
/// } detail: {
///     Text("Detail")  // detail
/// }
/// ```
public struct NavigationSplitView<Sidebar: View, Content: View, Detail: View>: View {
    public typealias Body = Never

    public let sidebar: Sidebar
    public let content: Content
    public let detail: Detail
    public let sidebarWidth: Int
    public let columnVisibility: Binding<NavigationSplitViewVisibility>?
    /// The column shown when the split view collapses to one, as SwiftUI
    /// keeps it. No backend collapses yet, so none reads it; it is kept for
    /// when one does.
    public let preferredCompactColumn: Binding<NavigationSplitViewColumn>?

    /// True when the content column is present (three-column mode).
    public var hasContentColumn: Bool { Content.self != EmptyView.self }

    public var body: Never { fatalError("NavigationSplitView is a primitive view") }
}

// MARK: - Two-column initializers

extension NavigationSplitView where Content == EmptyView {
    /// Two-column layout with configurable sidebar width.
    public init(sidebarWidth: Int = 250,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = sidebarWidth
        self.sidebar = sidebar()
        self.content = EmptyView()
        self.detail = detail()
        self.columnVisibility = nil
        self.preferredCompactColumn = nil
    }

    /// Two-column layout with column visibility control.
    public init(columnVisibility: Binding<NavigationSplitViewVisibility>,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 250
        self.sidebar = sidebar()
        self.content = EmptyView()
        self.detail = detail()
        self.columnVisibility = columnVisibility
        self.preferredCompactColumn = nil
    }
}

extension NavigationSplitView where Content == EmptyView {
    /// Two-column layout that collapses to `preferredCompactColumn`.
    public init(preferredCompactColumn: Binding<NavigationSplitViewColumn>,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 250
        self.sidebar = sidebar()
        self.content = EmptyView()
        self.detail = detail()
        self.columnVisibility = nil
        self.preferredCompactColumn = preferredCompactColumn
    }

    /// Two-column layout with column visibility control that collapses to
    /// `preferredCompactColumn`.
    public init(columnVisibility: Binding<NavigationSplitViewVisibility>,
                preferredCompactColumn: Binding<NavigationSplitViewColumn>,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 250
        self.sidebar = sidebar()
        self.content = EmptyView()
        self.detail = detail()
        self.columnVisibility = columnVisibility
        self.preferredCompactColumn = preferredCompactColumn
    }
}

// MARK: - Three-column initializers

extension NavigationSplitView {
    /// Three-column layout.
    public init(@ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder content: () -> Content,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 200
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
        self.columnVisibility = nil
        self.preferredCompactColumn = nil
    }

    /// Three-column layout with column visibility control.
    public init(columnVisibility: Binding<NavigationSplitViewVisibility>,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder content: () -> Content,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 200
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
        self.columnVisibility = columnVisibility
        self.preferredCompactColumn = nil
    }
}

extension NavigationSplitView {
    /// Three-column layout that collapses to `preferredCompactColumn`.
    public init(preferredCompactColumn: Binding<NavigationSplitViewColumn>,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder content: () -> Content,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 200
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
        self.columnVisibility = nil
        self.preferredCompactColumn = preferredCompactColumn
    }

    /// Three-column layout with column visibility control that collapses to
    /// `preferredCompactColumn`.
    public init(columnVisibility: Binding<NavigationSplitViewVisibility>,
                preferredCompactColumn: Binding<NavigationSplitViewColumn>,
                @ViewBuilder sidebar: () -> Sidebar,
                @ViewBuilder content: () -> Content,
                @ViewBuilder detail: () -> Detail) {
        self.sidebarWidth = 200
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
        self.columnVisibility = columnVisibility
        self.preferredCompactColumn = preferredCompactColumn
    }
}

/// A column of a `NavigationSplitView`, as in SwiftUI.
public struct NavigationSplitViewColumn: Hashable, Sendable {
    private enum Kind: Hashable, Sendable { case sidebar, content, detail }
    private let kind: Kind

    public static let sidebar = NavigationSplitViewColumn(kind: .sidebar)
    public static let content = NavigationSplitViewColumn(kind: .content)
    public static let detail = NavigationSplitViewColumn(kind: .detail)
}
