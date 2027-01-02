import Foundation
import WinSDK
import CWin32
import SwiftOpenUI

// Gradients in Canvas (docs/proposals/canvas-gradients-drag-gesture.md).
// A linear gradient is Direct2D's brush, in the canvas's own coordinates, so
// it follows scale(x:y:) like the path. Direct2D has no conic gradient: it
// is a bitmap of the canvas's pixels, each colored by its angle (the core's
// `conicGradientPixels`), kept until the gradient, its center or the
// transform changes.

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
                let t = transform
                guard let pixels = conicGradientPixels(
                    width: self.pixelWidth, height: self.pixelHeight, stops: stops, center: center,
                    startAngle: startAngle,
                    transform: (Double(t.m11), Double(t.m12), Double(t.m21), Double(t.m22), Double(t.dx), Double(t.dy))),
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
