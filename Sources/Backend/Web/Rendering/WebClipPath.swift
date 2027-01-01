import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import JavaScriptKit
import SwiftOpenUI

// MARK: - .clipShape with a custom shape

/// `path` as the data of an SVG path, which CSS takes as `path("…")`: closed
/// where it's open, as a fill is. Arcs and ellipses are Béziers. Without an
/// area it is one point, as an empty one wouldn't clip.
func webSVGPathData(_ path: Path) -> String {
    var data = "M0 0"
    /// After a closed subpath a line or curve starts from its start.
    var hasPoint = false
    func text(_ point: CGPoint) -> String {
        func number(_ value: CGFloat) -> String {
            value.isFinite ? "\((Double(value) * 1000).rounded() / 1000)" : "0"
        }
        return "\(number(point.x)) \(number(point.y))"
    }
    func move(_ point: CGPoint) { data += "M" + text(point); hasPoint = true }
    func line(_ point: CGPoint) { if hasPoint { data += "L" + text(point) } else { move(point) } }
    func arc(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat, from start: CGFloat, sweep: CGFloat) {
        func point(_ angle: CGFloat, _ t: CGFloat) -> CGPoint {
            CGPoint(x: center.x + rx * (cos(angle) - t * sin(angle)), y: center.y + ry * (sin(angle) + t * cos(angle)))
        }
        line(point(start, 0))
        let pieces = Int((abs(sweep) / (.pi / 2)).rounded(.up))
        guard pieces > 0 else { return }
        let step = sweep / CGFloat(pieces), t = 4 / 3 * tan(step / 4)
        for i in 0..<pieces {
            let a = start + CGFloat(i) * step, b = a + step
            data += "C" + text(point(a, t)) + " " + text(point(b, -t)) + " " + text(point(b, 0))
        }
    }
    for element in path.elements {
        switch element {
        case .moveTo(let point): move(point)
        case .lineTo(let point): line(point)
        case .curve(let end, let c1, let c2):
            if hasPoint { data += "C" + text(c1) + " " + text(c2) + " " + text(end) } else { move(end) }
        case .arc(let center, let radius, let start, let end, let clockwise):
            arc(center, radius, radius, from: start, sweep: webArcSweep(from: start, to: end, clockwise: clockwise))
        case .ellipse(let center, let rx, let ry):
            move(CGPoint(x: center.x + rx, y: center.y))
            arc(center, rx, ry, from: 0, sweep: 2 * .pi)
            data += "Z"
            hasPoint = false
        case .closeSubpath:
            if hasPoint { data += "Z" }
        }
    }
    return data
}

/// The signed sweep of an arc as SwiftUI draws it (measured, #692): a turn or
/// more in the direction asked is a full circle. Otherwise what is left after
/// whole turns counts, and nothing left is a full circle too.
func webArcSweep(from start: CGFloat, to end: CGFloat, clockwise: Bool) -> CGFloat {
    let turn = 2 * CGFloat.pi, rounding: CGFloat = 1e-6
    let angle = clockwise ? start - end : end - start
    guard angle.isFinite, abs(angle) > rounding else { return 0 }
    var rest = angle.truncatingRemainder(dividingBy: turn)
    if rest < 0 { rest += turn }
    if angle >= turn || rest < rounding { rest = turn }
    return clockwise ? -rest : rest
}

/// Clip `element` to the path that `shape` has in its size, whenever that
/// changes. Nothing else clips it: a path larger than the view shows what
/// reaches past it, as in SwiftUI.
func webClip(_ element: JSValue, to shape: some Shape) {
    func clip(_ width: Double, _ height: Double) {
        let path = shape.path(in: CGRect(x: 0, y: 0, width: width, height: height))
        _ = element.style.setProperty("clip-path", "path(\"\(webSVGPathData(path))\")")
    }
    var lastSize = (-1.0, -1.0)
    var observer: JSValue = .undefined
    let callback = webMakeClosure { entries in
        guard element.isConnected.boolean == true else {
            _ = observer.disconnect()
            return .undefined
        }
        guard let size = webObservedContentSize(entries), size != lastSize else { return .undefined }
        lastSize = size
        clip(size.width, size.height)
        return .undefined
    }
    observer = JSObject.global.ResizeObserver.function!.new(callback).jsValue
    _ = observer.observe(element)
}
