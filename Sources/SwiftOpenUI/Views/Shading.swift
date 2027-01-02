import Foundation

/// Describes how a shape is filled or stroked in a Canvas.
///
/// A gradient's points are in the Canvas's coordinates (logical points),
/// whatever path it fills.
public enum Shading {
    case color(Color)
    /// Colors along the line from `startPoint` to `endPoint`.
    case linearGradient(Gradient, startPoint: CGPoint, endPoint: CGPoint)
    /// Colors around `center`, clockwise from `angle`; zero is to the right.
    case conicGradient(Gradient, center: CGPoint, angle: Angle = .zero)

    /// RGBA values for a backend that paints one color. For a gradient, those
    /// of its first stop.
    public var colorComponents: (r: Double, g: Double, b: Double, a: Double) {
        let color: Color
        switch self {
        case .color(let c):
            color = c
        case .linearGradient(let gradient, _, _), .conicGradient(let gradient, _, _):
            color = gradient.stops.min { $0.location < $1.location }?.color ?? .clear
        }
        return (r: color.red, g: color.green, b: color.blue, a: color.alpha)
    }

    /// What a backend paints, with SwiftUI's rules for a gradient's stops
    /// applied (docs/proposals/canvas-gradients-drag-gesture.md).
    public var paint: ShadingPaint {
        switch self {
        case .color(let color):
            return .color(color)
        case .linearGradient(let gradient, let start, let end):
            return Self.paint(gradient) { stops in
                // No direction: the end's color everywhere.
                start.x == end.x && start.y == end.y ? .color(stops[stops.count - 1].color)
                    : .linearGradient(stops: stops, start: start, end: end)
            }
        case .conicGradient(let gradient, let center, let angle):
            return Self.paint(gradient) {
                .conicGradient(stops: $0, center: center, startAngle: angle.degrees * .pi / 180)
            }
        }
    }

    private static func paint(_ gradient: Gradient,
                              _ make: ([Gradient.Stop]) -> ShadingPaint) -> ShadingPaint {
        switch gradient.stops.count {
        case 0: return .nothing
        case 1: return .color(gradient.stops[0].color)
        default: return make(gradient.paintStops)
        }
    }
}

/// What a backend paints for a `Shading`. A gradient has two or more stops,
/// in order, from 0 to 1; the first and last colors go on outside them. Two
/// stops at one location are a hard edge.
///
/// A backend may blend two stops with or without their alpha applied: the
/// stops are such that it makes no visible difference.
public enum ShadingPaint {
    /// Nothing is drawn.
    case nothing
    case color(Color)
    case linearGradient(stops: [Gradient.Stop], start: CGPoint, end: CGPoint)
    /// `startAngle` is in radians, clockwise from the right, as are the stops.
    case conicGradient(stops: [Gradient.Stop], center: CGPoint, startAngle: Double)
}

extension Gradient {
    /// The stops in order, cut to 0...1, with more of them where the alpha
    /// changes. Needs at least one stop.
    var paintStops: [Stop] {
        let sorted = stops
            .map { Stop(color: $0.color, location: $0.location.isFinite ? $0.location : 0) }
            .enumerated()
            .sorted { ($0.element.location, $0.offset) < ($1.element.location, $1.offset) }
            .map(\.element)

        var cut = sorted.filter { (0...1).contains($0.location) }
        if sorted[0].location < 0 || cut.isEmpty {
            cut.insert(Stop(color: Self.color(at: 0, in: sorted), location: 0), at: 0)
        }
        if sorted[sorted.count - 1].location > 1 || cut.count == 1 {
            cut.append(Stop(color: Self.color(at: 1, in: sorted), location: 1))
        }

        var result = [cut[0]]
        for (from, to) in zip(cut, cut.dropFirst()) {
            for stop in Self.segment(from, to) where stop != result[result.count - 1] {
                result.append(stop)
            }
        }
        return result
    }

    /// The color at `location` of sorted stops, as SwiftUI blends them.
    private static func color(at location: Double, in sorted: [Stop]) -> Color {
        guard let next = sorted.firstIndex(where: { $0.location > location }) else {
            return sorted[sorted.count - 1].color
        }
        guard next > 0 else { return sorted[0].color }
        let from = sorted[next - 1], to = sorted[next]
        return blend(from.color, to.color, (location - from.location) / (to.location - from.location))
    }

    /// The stops from `from` to `to`. SwiftUI blends colors with their alpha
    /// applied; Canvas 2D and Direct2D blend them without, which shows where
    /// both the color and the alpha change.
    private static func segment(_ from: Stop, _ to: Stop) -> [Stop] {
        let a = from.color, b = to.color
        guard a.alpha != b.alpha, from.location != to.location else { return [from, to] }
        // A clear end has no color of its own: it takes the other's, and
        // both ways of blending are the same.
        if a.alpha == 0 { return [Stop(color: b.opacity(0), location: from.location), to] }
        if b.alpha == 0 { return [from, Stop(color: a.opacity(0), location: to.location)] }
        guard (a.red, a.green, a.blue) != (b.red, b.green, b.blue) else { return [from, to] }
        // With 16 steps the two differ by less than one level of 255.
        return [from] + (1..<16).map { step in
            let t = Double(step) / 16
            return Stop(color: blend(a, b, t),
                        location: from.location + (to.location - from.location) * t)
        } + [to]
    }

    /// `a` to `b` at `t`, blended with their alpha applied.
    private static func blend(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let alpha = a.alpha + (b.alpha - a.alpha) * t
        guard alpha > 0 else { return .clear }
        func mix(_ x: Double, _ y: Double) -> Double {
            (x * a.alpha * (1 - t) + y * b.alpha * t) / alpha
        }
        return Color(red: mix(a.red, b.red), green: mix(a.green, b.green),
                     blue: mix(a.blue, b.blue), opacity: alpha)
    }
}
