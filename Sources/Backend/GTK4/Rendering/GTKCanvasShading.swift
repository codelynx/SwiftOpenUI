import CGTK
import Foundation
import SwiftOpenUI

// Gradients in Canvas (docs/proposals/canvas-gradients-drag-gesture.md), in
// the canvas's own coordinates: they follow scale(x:y:) like the path. Cairo
// has linear ones, but no conic one: that is the core's image
// (`conicGradientPixels`), made at the screen's scale.

extension DrawingContext {
    /// Make `shading` the source for the path set on the context, whose
    /// stroke or fill `measure` measures; false if nothing is to be drawn.
    func setSource(
        _ shading: Shading,
        measure: (OpaquePointer, UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>,
                  UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>) -> Void
    ) -> Bool {
        switch shading.paint {
        case .nothing:
            return false
        case .color(let color):
            gtk_swift_cairo_set_source_rgba(cr, color.red, color.green, color.blue, color.alpha)
        case .linearGradient(let stops, let start, let end):
            let pattern = cairo_pattern_create_linear(start.x, start.y, end.x, end.y)
            for stop in stops {
                let color = stop.color
                cairo_pattern_add_color_stop_rgba(pattern, stop.location, color.red, color.green, color.blue, color.alpha)
            }
            cairo_pattern_set_extend(pattern, CAIRO_EXTEND_PAD)
            cairo_set_source(cr, pattern)
            cairo_pattern_destroy(pattern)
        case .conicGradient(let stops, let center, let startAngle):
            // From the canvas's points to the screen's pixels.
            var matrix = cairo_matrix_t()
            cairo_get_matrix(cr, &matrix)
            let scale = GTKConicImages.scale
            (matrix.xx, matrix.xy, matrix.x0) = (matrix.xx * scale, matrix.xy * scale, matrix.x0 * scale)
            (matrix.yx, matrix.yy, matrix.y0) = (matrix.yx * scale, matrix.yy * scale, matrix.y0 * scale)
            // The pixels the path reaches, within the canvas.
            var drawn = (x1: 0.0, y1: 0.0, x2: 0.0, y2: 0.0), clip = drawn
            measure(cr, &drawn.x1, &drawn.y1, &drawn.x2, &drawn.y2)
            cairo_clip_extents(cr, &clip.x1, &clip.y1, &clip.x2, &clip.y2)
            let area = CGRect(x: drawn.x1, y: drawn.y1, width: drawn.x2 - drawn.x1, height: drawn.y2 - drawn.y1)
                .intersection(CGRect(x: clip.x1, y: clip.y1, width: clip.x2 - clip.x1, height: clip.y2 - clip.y1))
            guard !area.isEmpty else { return false }
            let corners = [(area.minX, area.minY), (area.maxX, area.minY), (area.minX, area.maxY), (area.maxX, area.maxY)].map {
                (x: $0.0 * matrix.xx + $0.1 * matrix.xy + matrix.x0, y: $0.0 * matrix.yx + $0.1 * matrix.yy + matrix.y0)
            }
            let left = corners.map(\.x).min()!.rounded(.down), top = corners.map(\.y).min()!.rounded(.down)
            let right = corners.map(\.x).max()!.rounded(.up), bottom = corners.map(\.y).max()!.rounded(.up)
            guard right - left <= 16384, bottom - top <= 16384 else { return false }
            matrix.x0 -= left
            matrix.y0 -= top
            let key = GTKConicImages.Key(
                width: Int(right - left), height: Int(bottom - top), stops: stops, center: center, startAngle: startAngle,
                transform: [matrix.xx, matrix.yx, matrix.xy, matrix.yy, matrix.x0, matrix.y0])
            guard let image = GTKConicImages.image(for: key) else { return false }
            let pattern = cairo_pattern_create_for_surface(image)
            cairo_pattern_set_matrix(pattern, &matrix)
            cairo_pattern_set_filter(pattern, CAIRO_FILTER_BILINEAR)
            cairo_pattern_set_extend(pattern, CAIRO_EXTEND_PAD)
            cairo_set_source(cr, pattern)
            cairo_pattern_destroy(pattern)
        }
        return true
    }
}

/// How many pixels of the screen one point of `widget` takes.
func gtkSurfaceScale(of widget: UnsafeMutablePointer<GtkWidget>) -> Double {
    if let native = gtk_widget_get_native(widget), let surface = gtk_native_get_surface(native) {
        return gdk_surface_get_scale(surface)
    }
    return Double(gtk_widget_get_scale_factor(widget))
}

/// The images of the conic gradients drawn last. Not kept with a canvas: a
/// full rebuild, as at each step of a drag, makes a new one.
enum GTKConicImages {
    struct Key: Equatable {
        let width: Int, height: Int
        let stops: [Gradient.Stop]
        let center: CGPoint
        let startAngle: Double
        /// xx, yx, xy, yy, x0, y0.
        let transform: [Double]
    }

    /// The screen's scale for the canvas being drawn; 1 outside one.
    static var scale = 1.0

    /// The last used first.
    private static var kept: [(key: Key, surface: OpaquePointer)] = []
    static var count: Int { kept.count }
    /// Pixels kept at most, 32 MB, besides the newest image.
    private static let limit = 8 << 20

    static func image(for key: Key) -> OpaquePointer? {
        if let index = kept.firstIndex(where: { $0.key == key }) {
            let found = kept.remove(at: index)
            kept.insert(found, at: 0)
            return found.surface
        }
        let t = key.transform
        guard let pixels = conicGradientPixels(
            width: key.width, height: key.height, stops: key.stops, center: key.center, startAngle: key.startAngle,
            transform: (m11: t[0], m12: t[1], m21: t[2], m22: t[3], dx: t[4], dy: t[5])),
            let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, gint(key.width), gint(key.height)),
            let data = cairo_image_surface_get_data(surface) else { return nil }
        let stride = Int(cairo_image_surface_get_stride(surface))
        pixels.withUnsafeBytes { from in
            for row in 0..<key.height {
                memcpy(data + row * stride, from.baseAddress! + row * key.width * 4, key.width * 4)
            }
        }
        cairo_surface_mark_dirty(surface)
        kept.insert((key, surface), at: 0)
        while let last = kept.last, kept.count > 1,
              kept.count > 16 || kept.reduce(0, { $0 + $1.key.width * $1.key.height }) > limit {
            cairo_surface_destroy(last.surface)
            kept.removeLast()
        }
        return surface
    }
}
