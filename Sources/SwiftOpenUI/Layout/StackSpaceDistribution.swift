/// How a stack child takes space along the stack's axis, for
/// `distributeStackSpace`.
/// Dimensions are logical points (1pt = 1px at 100% scale); see docs/architecture/logical-coordinates.md.
public enum StackFlexChild: Equatable {
    /// A child with one size along the axis, such as a Text or a fixed frame.
    case fixed(Double)
    /// A `Spacer`. `minLength` is the Spacer's own `minLength`, or
    /// `defaultSpacerMinLength` when it is nil, whatever the stack's spacing.
    case spacer(minLength: Double)
    /// A child that can grow, such as a `Color` or `.frame(maxWidth: .infinity)`,
    /// between `min` and `max` (nil for no limit).
    case flexible(min: Double = 0, max: Double? = nil, priority: Double = 0)
}

/// The length a `Spacer` with a nil `minLength` keeps in a stack. SwiftUI uses
/// 8 even in `HStack(spacing: 0)`, so it doesn't come from the stack's spacing.
public let defaultSpacerMinLength: Double = 8

/// Split `available` length along a stack's axis between its children, as
/// SwiftUI does (#131). `available` excludes stack spacing; SwiftUI adds none
/// beside a Spacer, so callers leave those gaps out.
///
/// 1. Fixed children get their size; Spacers and flexible children start at
///    their minimum.
/// 2. Flexible children share what's left, highest `priority` first. Children
///    of equal priority get equal sizes, each kept within its own min and max;
///    what a capped child can't take goes back to the others.
/// 3. Spacers share whatever is still left, evenly: when every flexible child
///    is capped, or when there are none.
///
/// When the minimums don't fit, every child gets its minimum and the stack
/// overflows.
public func distributeStackSpace(_ available: Double, children: [StackFlexChild]) -> [Double] {
    var sizes = children.map { child -> Double in
        switch child {
        case .fixed(let size): return max(0, size)
        case .spacer(let minLength): return max(0, minLength)
        case .flexible(let min, _, _): return max(0, min)
        }
    }
    var leftover = available - sizes.reduce(0, +)
    guard leftover > 0 else { return sizes }

    // Flexible children, by priority, highest first.
    let flexible: [(index: Int, min: Double, max: Double?, priority: Double)] =
        children.enumerated().compactMap { index, child in
            guard case .flexible(_, let max, let priority) = child else { return nil }
            return (index, sizes[index], max.map { Swift.max($0, sizes[index]) }, priority)
        }
    for priority in Set(flexible.map(\.priority)).sorted(by: >) where leftover > 0 {
        let group = flexible.filter { $0.priority == priority }
        let budget = leftover + group.reduce(0) { $0 + $1.min }
        let shares = equalShares(budget, limits: group.map { ($0.min, $0.max) })
        for (member, share) in zip(group, shares) { sizes[member.index] = share }
        leftover = budget - shares.reduce(0, +)
    }

    // Spacers take what's still left.
    let spacers = children.indices.filter {
        if case .spacer = children[$0] { return true } else { return false }
    }
    if leftover > 0 && !spacers.isEmpty {
        let budget = leftover + spacers.reduce(0) { $0 + sizes[$1] }
        let shares = equalShares(budget, limits: spacers.map { (sizes[$0], nil) })
        for (index, share) in zip(spacers, shares) { sizes[index] = share }
    }
    return sizes
}

/// Split `budget` into sizes as equal as each child's `min`...`max` allows.
/// The sizes add up to `budget` unless every child is at its max.
func equalShares(_ budget: Double, limits: [(min: Double, max: Double?)]) -> [Double] {
    var sizes = limits.map(\.min)
    var open = Array(limits.indices)
    var remaining = budget
    while !open.isEmpty {
        let share = remaining / Double(open.count)
        // A child whose min is above the share keeps its min; settle those
        // first, since they lower the share of the rest.
        let atMin = open.filter { limits[$0].min > share }
        let settled = atMin.isEmpty
            ? open.filter { limits[$0].max.map { $0 < share } ?? false }
            : atMin
        if settled.isEmpty {
            for i in open { sizes[i] = share }
            break
        }
        for i in settled {
            sizes[i] = atMin.isEmpty ? limits[i].max! : limits[i].min
            remaining -= sizes[i]
        }
        open.removeAll { settled.contains($0) }
    }
    return sizes
}
