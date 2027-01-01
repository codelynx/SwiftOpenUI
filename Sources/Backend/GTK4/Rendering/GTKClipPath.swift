import CGTK
import CGTKBridge
import Foundation
import SwiftOpenUI

// MARK: - .clipShape with a custom shape (#706)

/// A box that shows what is in it only inside the path that `shape` has in its
/// size. Nothing else clips it: a path larger than the view shows what reaches
/// past it, as in SwiftUI. Before GTK 4.14 it clips to its own rectangle.
func gtkClipBox(_ shape: some Shape) -> UnsafeMutablePointer<GtkWidget> {
    let path = PathBox { shape.path(in: $0) }
    return gtk_swift_clip_box_new({ cr, width, height, data in
        let size = CGSize(width: Double(width), height: Double(height))
        let path = Unmanaged<PathBox>.fromOpaque(data!).takeUnretainedValue().path
        gtkAddPath(path(CGRect(origin: .zero, size: size)), to: cr!)
    }, Unmanaged.passRetained(path).toOpaque()) { Unmanaged<PathBox>.fromOpaque($0!).release() }
}

private final class PathBox {
    let path: (CGRect) -> Path
    init(_ path: @escaping (CGRect) -> Path) { self.path = path }
}

// MARK: - Paths in Cairo

/// Make `path` the path of `cr`, for a fill, a stroke or a clip. Without a
/// point to start from, a line or curve adds nothing, as in SwiftUI.
func gtkAddPath(_ path: Path, to cr: OpaquePointer) {
    // Cairo's own limit is about 8 million.
    func number(_ value: CGFloat) -> Double { value.isNaN ? 0 : min(max(Double(value), -1e6), 1e6) }
    gtk_swift_cairo_new_path(cr)
    for element in path.elements {
        switch element {
        case .moveTo(let point):
            gtk_swift_cairo_move_to(cr, number(point.x), number(point.y))
        case .lineTo(let point):
            guard cairo_has_current_point(cr) != 0 else { continue }
            gtk_swift_cairo_line_to(cr, number(point.x), number(point.y))
        case .curve(let end, let c1, let c2):
            guard cairo_has_current_point(cr) != 0 else { continue }
            gtk_swift_cairo_curve_to(cr, number(c1.x), number(c1.y), number(c2.x), number(c2.y), number(end.x), number(end.y))
        case .arc(let center, let radius, let start, let end, let clockwise):
            guard start.isFinite, end.isFinite else { continue }
            // `clockwise` is toward smaller angles, as in SwiftUI: cairo_arc_negative.
            let arc = clockwise ? gtk_swift_cairo_arc_negative : gtk_swift_cairo_arc
            arc(cr, number(center.x), number(center.y), number(radius),
                Double(start), gtkArcEnd(from: Double(start), to: Double(end), clockwise: clockwise))
        case .ellipse(let center, let radiusX, let radiusY):
            // A subpath of its own. The next line starts at its rightmost point.
            let x = number(center.x), y = number(center.y), rx = abs(number(radiusX)), ry = abs(number(radiusY))
            gtk_swift_cairo_move_to(cr, x + rx, y)
            guard rx > 0, ry > 0 else { continue }
            gtk_swift_cairo_save(cr)
            gtk_swift_cairo_scale(cr, 1, ry / rx)
            gtk_swift_cairo_arc(cr, x, y * (rx / ry), rx, 0, 2 * .pi)
            gtk_swift_cairo_restore(cr)
            gtk_swift_cairo_close_path(cr)
        case .closeSubpath:
            gtk_swift_cairo_close_path(cr)
        }
    }
}
