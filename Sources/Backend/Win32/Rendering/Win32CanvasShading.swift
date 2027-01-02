import Foundation
import WinSDK
import CWin32
import SwiftOpenUI

// Gradients in Canvas (docs/proposals/canvas-gradients-drag-gesture.md).
// A linear gradient is Direct2D's brush, in the canvas's own coordinates, so
// it follows scale(x:y:) like the path. Direct2D has no conic gradient: it
// is a bitmap of the canvas's pixels, each colored by its angle, kept until
// the gradient, its center or the transform changes.

/// A gradient's stops for the D2D shim, in the order given: `paint` stops
/// are in order already, and two at one location must stay in their order.
func win32PaintStops(_ stops: [Gradient.Stop]) -> (positions: [Float], rgba: [Float]) {
    (stops.map { Float($0.location) },
     stops.flatMap { [Float($0.color.red), Float($0.color.green), Float($0.color.blue), Float($0.color.alpha)] })
}

/// A 2D transform, as Direct2D takes it: x' = x m11 + y m21 + dx.
struct Win32Transform: Equatable {
    var m11: Float, m12: Float, m21: Float, m22: Float, dx: Float, dy: Float

    var inverse: Win32Transform? {
        let det = m11 * m22 - m12 * m21
        guard det != 0, det.isFinite else { return nil }
        return Win32Transform(
            m11: m22 / det, m12: -m12 / det, m21: -m21 / det, m22: m11 / det,
            dx: (m21 * dy - m22 * dx) / det, dy: (m12 * dx - m11 * dy) / det)
    }
}

/// A conic gradient's premultiplied BGRA pixels for a `width` x `height`
/// target, where `transform` maps the canvas's points to the target's
/// pixels. Each pixel takes the color at the angle of its center: no seams
/// between sectors. Nil if the transform can't be inverted.
func win32ConicPixels(width: Int, height: Int, stops: [Gradient.Stop], center: CGPoint,
                      startAngle: Double, transform: Win32Transform) -> [UInt32]? {
    guard width > 0, height > 0, let toPoints = transform.inverse else { return nil }
    let table = win32GradientTable(stops)
    let count = Double(table.count)
    let cx = Double(center.x), cy = Double(center.y)
    let a = Double(toPoints.m11), b = Double(toPoints.m12), c = Double(toPoints.m21)
    let d = Double(toPoints.m22), e = Double(toPoints.dx), f = Double(toPoints.dy)
    let turn = 2 * Double.pi
    var pixels = [UInt32](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBufferPointer { out in
        for row in 0..<height {
            let py = Double(row) + 0.5
            for column in 0..<width {
                let px = Double(column) + 0.5
                let x = px * a + py * c + e - cx
                let y = px * b + py * d + f - cy
                // Clockwise from the right, as y grows downward.
                var t = (atan2(y, x) - startAngle) / turn
                t -= t.rounded(.down)
                out[row * width + column] = table[min(table.count - 1, Int(t * count))]
            }
        }
    }
    return pixels
}

/// The gradient's premultiplied BGRA colors at 4096 places from 0 to 1,
/// each at the middle of its part. Stops blend without their alpha applied,
/// as Direct2D's do; core's stops make that the same as SwiftUI.
private func win32GradientTable(_ stops: [Gradient.Stop]) -> [UInt32] {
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

/// A canvas's conic gradient brushes, kept while a paint after paint uses
/// them. A brush belongs to one render target.
final class Win32ConicBrushCache {
    struct Key: Equatable {
        let target: UnsafeRawPointer
        let stops: [Float]
        let center: CGPoint
        let startAngle: Double
        let transform: Win32Transform
        let width: Int, height: Int
    }

    private var entries: [(key: Key, brush: D2DBrush, used: Bool)] = []

    func brush(for key: Key, make: () -> D2DBrush?) -> D2DBrush? {
        if let index = entries.firstIndex(where: { $0.key == key }) {
            entries[index].used = true
            return entries[index].brush
        }
        guard let brush = make() else { return nil }
        entries.append((key, brush, true))
        return brush
    }

    /// After a paint on `target`: drop the brushes it didn't use.
    func endPaint(target: D2DRenderTarget) {
        let painted = UnsafeRawPointer(target)
        entries.removeAll { entry in
            guard entry.key.target == painted, !entry.used else { return false }
            d2d1_Brush_Release(entry.brush)
            return true
        }
        for index in entries.indices where entries[index].key.target == painted { entries[index].used = false }
    }

    /// The render target is going away, or is new.
    func removeAll() {
        entries.forEach { d2d1_Brush_Release($0.brush) }
        entries = []
    }

    var count: Int { entries.count }

    deinit { removeAll() }
}

extension D2DCanvasContext {
    var transform: Win32Transform { Win32Transform(m11: m11, m12: m12, m21: m21, m22: m22, dx: dx, dy: dy) }

    /// Run `draw` with a brush for `shading`; nothing for `.nothing`.
    func withBrush(for shading: Shading, _ draw: (D2DBrush) -> Void) {
        switch shading.paint {
        case .nothing:
            return
        case .color(let color):
            d2d1_SolidColorBrush_SetColor(brush, Float(color.red), Float(color.green),
                                          Float(color.blue), Float(color.alpha))
            draw(brush)
        case .linearGradient(let stops, let start, let end):
            let (positions, rgba) = win32PaintStops(stops)
            var gradient: D2DBrush?
            let hr = positions.withUnsafeBufferPointer { p in
                rgba.withUnsafeBufferPointer { c in
                    d2d1_RenderTarget_CreateLinearGradientBrush(
                        renderTarget, p.baseAddress!, c.baseAddress!, UINT32(positions.count),
                        Float(start.x), Float(start.y), Float(end.x), Float(end.y), &gradient)
                }
            }
            guard hr >= 0, let gradient else { return }
            draw(gradient)
            d2d1_Brush_Release(gradient)
        case .conicGradient(let stops, let center, let startAngle):
            let transform = self.transform
            let make = { () -> D2DBrush? in
                guard let pixels = win32ConicPixels(
                    width: self.pixelWidth, height: self.pixelHeight, stops: stops, center: center,
                    startAngle: startAngle, transform: transform),
                    let inverse = transform.inverse else { return nil }
                var brush: D2DBrush?
                let hr = pixels.withUnsafeBufferPointer {
                    d2d1_RenderTarget_CreateBitmapBrush(self.renderTarget, $0.baseAddress!, UINT32(self.pixelWidth),
                                                        UINT32(self.pixelHeight), &brush)
                }
                guard hr >= 0, let brush else { return nil }
                // The bitmap's pixels are the target's: undo the canvas's
                // transform, which the target applies to the brush.
                d2d1_Brush_SetTransform(brush, inverse.m11, inverse.m12, inverse.m21, inverse.m22,
                                        inverse.dx, inverse.dy)
                return brush
            }
            if let cache = conicCache {
                let (positions, rgba) = win32PaintStops(stops)
                let key = Win32ConicBrushCache.Key(
                    target: UnsafeRawPointer(renderTarget), stops: positions + rgba, center: center,
                    startAngle: startAngle, transform: transform, width: pixelWidth, height: pixelHeight)
                if let brush = cache.brush(for: key, make: make) { draw(brush) }
            } else if let brush = make() {
                draw(brush)
                d2d1_Brush_Release(brush)
            }
        }
    }
}
