/// Sentinel value for HStack/VStack spacing meaning "use the system
/// default spacing" (~8pt). Backends translate this to their platform
/// convention. Callers passing an explicit non-negative value get that
/// exact spacing; callers omitting the argument get the default.
public let stackDefaultSpacing: Int = -1

/// Resolve an HStack/VStack spacing argument to the effective pixel
/// gap a backend should apply. Negative values are treated as the
/// system default (~8pt); non-negative values pass through unchanged.
public func resolveStackSpacing(_ spacing: Int) -> Int {
    spacing < 0 ? 8 : spacing
}

/// What a view shows at the edge that faces a stack neighbor, for
/// SwiftUI's default spacing: text (a `Text`, an `Image(systemName:)`, or
/// a stack whose child at that edge is text) or anything else. Modifiers
/// that don't change the edge (`.frame`, `.background`, `.border`,
/// `.foregroundColor`) keep it; `.padding` makes it `.other`.
public enum StackSpacingEdge: Sendable, Equatable {
    case text
    case other
}

/// SwiftUI's default gap, in points, between two neighbors in a stack
/// with default spacing. Measured on macOS (the `spacing-*` layout-parity
/// fixtures): text-like neighbors in a VStack touch (0); every other pair,
/// and every pair in an HStack, is 8. SwiftUI derives text gaps from font
/// metrics, so they're within 0.15 pt of this, except e.g. a `.headline`
/// over a `.caption` (1.5).
public func defaultStackSpacing(between first: StackSpacingEdge, and second: StackSpacingEdge,
                                axis: Axis) -> Int {
    if axis == .vertical && first == .text && second == .text { return 0 }
    return resolveStackSpacing(stackDefaultSpacing)
}

/// A view that arranges its children vertically.
/// Dimensions are logical points (1pt = 1px at 100% scale); see docs/architecture/logical-coordinates.md.
public struct VStack<Content: View>: View, MultiChildView, PrimitiveView {
    public typealias Body = Never

    public let alignment: HorizontalAlignment
    public let spacing: Int
    public let content: Content

    public init(
        alignment: HorizontalAlignment = .center,
        spacing: Int = stackDefaultSpacing,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: Never { fatalError("VStack is a primitive view") }

    public var children: [any View] {
        containerChildren(of: content)
    }
}

/// A view that arranges its children horizontally.
/// Dimensions are logical points (1pt = 1px at 100% scale); see docs/architecture/logical-coordinates.md.
public struct HStack<Content: View>: View, MultiChildView, PrimitiveView {
    public typealias Body = Never

    public let alignment: VerticalAlignment
    public let spacing: Int
    public let content: Content

    public init(
        alignment: VerticalAlignment = .center,
        spacing: Int = stackDefaultSpacing,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: Never { fatalError("HStack is a primitive view") }

    public var children: [any View] {
        containerChildren(of: content)
    }
}

/// A view that overlays its children on top of each other.
public struct ZStack<Content: View>: View, MultiChildView, PrimitiveView {
    public typealias Body = Never

    public let alignment: Alignment
    public let content: Content

    public init(
        alignment: Alignment = .center,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.content = content()
    }

    public var body: Never { fatalError("ZStack is a primitive view") }

    public var children: [any View] {
        containerChildren(of: content)
    }
}
