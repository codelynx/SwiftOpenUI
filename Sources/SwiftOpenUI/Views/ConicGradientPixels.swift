import Foundation

/// A conic gradient as an image, for a backend whose drawing API has none
/// (Cairo, Direct2D): `width` x `height` pixels, each 0xAARRGGBB with the
/// alpha applied. In memory that is Cairo's ARGB32 and Direct2D's
/// premultiplied B8G8R8A8.
///
/// `stops`, `center` and `startAngle` are those of
/// `ShadingPaint.conicGradient`. `transform` maps the canvas's points to the
/// pixels: x' = x m11 + y m21 + dx, y' = x m12 + y m22 + dy. Each pixel takes
/// the color at the angle of its center, so there are no seams. Nil for an
/// empty image, or a transform that can't be inverted.
///
/// Keep the image until one of these changes: it isn't free.
public func conicGradientPixels(
    width: Int, height: Int, stops: [Gradient.Stop], center: CGPoint, startAngle: Double,
    transform: (m11: Double, m12: Double, m21: Double, m22: Double, dx: Double, dy: Double)
) -> [UInt32]? {
    let det = transform.m11 * transform.m22 - transform.m12 * transform.m21
    guard width > 0, height > 0, !stops.isEmpty, det != 0, det.isFinite else { return nil }
    let table = gradientTable(stops)
    let count = Double(table.count), turn = 2 * Double.pi
    // From a pixel back to the canvas's points.
    let a = transform.m22 / det, b = -transform.m12 / det
    let c = -transform.m21 / det, d = transform.m11 / det
    // The center in pixels.
    let cx = Double(center.x) * transform.m11 + Double(center.y) * transform.m21 + transform.dx
    let cy = Double(center.x) * transform.m12 + Double(center.y) * transform.m22 + transform.dy
    var pixels = [UInt32](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBufferPointer { out in
        for row in 0..<height {
            let py = Double(row) + 0.5 - cy
            for column in 0..<width {
                let px = Double(column) + 0.5 - cx
                // Clockwise from the right, as y grows downward.
                var t = (atan2(px * b + py * d, px * a + py * c) - startAngle) / turn
                t -= t.rounded(.down)
                out[row * width + column] = table[min(table.count - 1, Int(t * count))]
            }
        }
    }
    return pixels
}

/// The gradient's premultiplied colors at 4096 places from 0 to 1,
/// each at the middle of its part. Stops blend without their alpha applied,
/// which `paintStops` makes the same as SwiftUI.
private func gradientTable(_ stops: [Gradient.Stop]) -> [UInt32] {
    let size = 4096
    var table = [UInt32](repeating: 0, count: size)
    var next = 0
    for index in 0..<size {
        let t = (Double(index) + 0.5) / Double(size)
        while next < stops.count, stops[next].location <= t { next += 1 }
        let color: (Double, Double, Double, Double)
        if next == 0 {
            let s = stops[0].color
            color = (s.red, s.green, s.blue, s.alpha)
        } else if next == stops.count {
            let s = stops[stops.count - 1].color
            color = (s.red, s.green, s.blue, s.alpha)
        } else {
            let from = stops[next - 1], to = stops[next]
            let span = to.location - from.location
            let u = span > 0 ? (t - from.location) / span : 1
            func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * u }
            color = (mix(from.color.red, to.color.red), mix(from.color.green, to.color.green),
                     mix(from.color.blue, to.color.blue), mix(from.color.alpha, to.color.alpha))
        }
        let alpha = min(max(color.3, 0), 1)
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * alpha * 255).rounded()) }
        table[index] = UInt32((alpha * 255).rounded()) << 24 | byte(color.0) << 16 | byte(color.1) << 8 | byte(color.2)
    }
    return table
}
