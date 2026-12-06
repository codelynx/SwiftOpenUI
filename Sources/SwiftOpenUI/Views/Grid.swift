/// A 2D grid layout.
///
/// Two modes:
/// 1. **Auto-wrap**: flat children wrap to the next row after `columns` items.
/// 2. **Explicit rows**: use `GridRow` children for row grouping with column spans.
public struct Grid<Content: View>: View {
    public typealias Body = Never

    public let columns: Int
    public let hSpacing: Int
    public let vSpacing: Int
    public let content: Content
    public let useExplicitRows: Bool

    /// Auto-wrap initializer (SwiftOpenUI only). `columns` has no default,
    /// so a bare `Grid { GridRow { … } }` is SwiftUI's explicit-row grid,
    /// not ambiguous between the two.
    public init(columns: Int, spacing: Int = 0, @ViewBuilder content: () -> Content) {
        self.columns = max(1, columns)
        self.hSpacing = max(0, spacing)
        self.vSpacing = max(0, spacing)
        self.content = content()
        self.useExplicitRows = false
    }

    /// Explicit row initializer, as in SwiftUI: use with GridRow children.
    /// Spacing left out (or negative) is the default spacing, 8 pt, as in
    /// SwiftUI and as stacks resolve `stackDefaultSpacing`; it was 0.
    public init(horizontalSpacing: Int = stackDefaultSpacing, verticalSpacing: Int = stackDefaultSpacing,
                @ViewBuilder content: () -> Content) {
        self.columns = 0
        self.hSpacing = resolveStackSpacing(horizontalSpacing)
        self.vSpacing = resolveStackSpacing(verticalSpacing)
        self.content = content()
        self.useExplicitRows = true
    }

    public var body: Never { fatalError("Grid is a primitive view") }
}
