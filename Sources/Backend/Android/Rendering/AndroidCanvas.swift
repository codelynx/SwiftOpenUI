import Foundation
import SwiftOpenUI

/// Draws a canvas of this size, in logical points: what Kotlin plays back.
typealias AndroidCanvasDrawing = (_ width: Double, _ height: Double) -> [Double]

/// The canvases of the newest render, by node. Kotlin asks for a drawing once
/// Compose has given the canvas a size; the JSON only says that there is one.
var androidCanvasDrawings: [Int64: AndroidCanvasDrawing] = [:]

/// Counts the renders. A canvas carries it, as Compose draws nothing anew for
/// the same JSON, and what a canvas draws isn't in there.
var androidRenderPass = 0

extension Canvas: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        guard usesLayoutSize || (width <= 0 && height <= 0) else {
            let handler = drawHandler
            return androidRenderView(Canvas { context, size in handler(context, Int(size.width), Int(size.height)) }
                .frame(width: width > 0 ? Double(width) : nil, height: height > 0 ? Double(height) : nil))
        }
        let node = RenderNode(type: "canvas")
        node.id = androidCurrentNodeId()
        node.props["pass"] = "\(androidRenderPass)"
        let draw = sizedDrawHandler ?? { [drawHandler] in drawHandler($0, Int($1.width), Int($1.height)) }
        let bound = androidBindingRenderEnvironment(draw)
        androidCanvasDrawings[node.id] = { width, height in
            let recorder = DrawingRecorder()
            withExtendedLifetime(recorder) {
                let pointer = OpaquePointer(Unmanaged.passUnretained(recorder).toOpaque())
                bound(DrawingContext(cr: pointer), CGSize(width: width, height: height))
            }
            return androidEncode(recorder.commands)
        }
        return node
    }
}

// MARK: - Drawing

extension DrawingContext {
    private var recorder: DrawingRecorder {
        Unmanaged<DrawingRecorder>.fromOpaque(UnsafeMutableRawPointer(cr)).takeUnretainedValue()
    }

    public func setColor(r: Double, g: Double, b: Double) { recorder.setColor(r: r, g: g, b: b) }
    public func setColor(r: Double, g: Double, b: Double, a: Double) { recorder.setColor(r: r, g: g, b: b, a: a) }
    public func setLineWidth(_ width: Double) { recorder.setLineWidth(width) }
    public func setLineCap(_ cap: LineCap) { recorder.setLineCap(cap) }
    public func setLineJoin(_ join: LineJoin) { recorder.setLineJoin(join) }

    public func moveTo(x: Double, y: Double) { recorder.moveTo(x: x, y: y) }
    public func lineTo(x: Double, y: Double) { recorder.lineTo(x: x, y: y) }
    public func rectangle(x: Double, y: Double, width: Double, height: Double) {
        recorder.rectangle(x: x, y: y, width: width, height: height)
    }
    public func arc(centerX: Double, centerY: Double, radius: Double,
                    startAngle: Double = 0, endAngle: Double = .pi * 2) {
        recorder.arc(centerX: centerX, centerY: centerY, radius: radius, startAngle: startAngle, endAngle: endAngle)
    }

    public func stroke() { recorder.stroke() }
    public func fill() { recorder.fill() }
    public func paint() { recorder.paint() }

    public func save() { recorder.save() }
    public func restore() { recorder.restore() }
    public func scale(x: Double, y: Double) { recorder.scale(x: x, y: y) }

    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle = StrokeStyle()) {
        recorder.stroke(path, with: shading, style: style)
    }
    public func stroke(_ path: Path, with shading: Shading, lineWidth: Double) {
        recorder.stroke(path, with: shading, style: StrokeStyle(lineWidth: CGFloat(lineWidth)))
    }
    public func fill(_ path: Path, with shading: Shading) { recorder.fill(path, with: shading) }
}

// MARK: - To Kotlin

/// The commands as numbers, for `CanvasPlayer.kt`, which reads them in the
/// same order. Numbers cross to Kotlin much faster than text.
func androidEncode(_ commands: [DrawingCommand]) -> [Double] {
    var out: [Double] = []

    func add(_ stops: [Gradient.Stop]) {
        out.append(Double(stops.count))
        for stop in stops {
            out += [stop.location, stop.color.red, stop.color.green, stop.color.blue, stop.color.alpha]
        }
    }

    func add(_ paint: ShadingPaint) {
        switch paint {
        case .nothing:
            out += [0, 0, 0, 0, 0]
        case .color(let color):
            out += [0, color.red, color.green, color.blue, color.alpha]
        case .linearGradient(let stops, let start, let end):
            out += [1, Double(start.x), Double(start.y), Double(end.x), Double(end.y)]
            add(stops)
        case .conicGradient(let stops, let center, let startAngle):
            out += [2, Double(center.x), Double(center.y), startAngle * 180 / .pi]
            add(stops)
        }
    }

    func add(_ elements: [PathElement]) {
        out.append(Double(elements.count))
        for element in elements {
            switch element {
            case .moveTo(let p):
                out += [0, Double(p.x), Double(p.y)]
            case .lineTo(let p):
                out += [1, Double(p.x), Double(p.y)]
            case .curve(let end, let c1, let c2):
                out += [2, Double(c1.x), Double(c1.y), Double(c2.x), Double(c2.y), Double(end.x), Double(end.y)]
            case .arc(let center, let radius, let start, let end, let clockwise):
                let sweep = PathElement.arcSweep(from: Double(start), to: Double(end), clockwise: clockwise)
                out += [3, Double(center.x), Double(center.y), Double(radius),
                        Double(start) * 180 / .pi, sweep * 180 / .pi]
            case .ellipse(let center, let rx, let ry):
                out += [4, Double(center.x), Double(center.y), Double(rx), Double(ry)]
            case .closeSubpath:
                out.append(5)
            }
        }
    }

    for command in commands {
        switch command {
        case .fill(let elements, let paint):
            out.append(1)
            add(paint)
            add(elements)
        case .stroke(let elements, let paint, let style):
            out.append(2)
            add(paint)
            out.append(Double(style.lineWidth))
            switch style.lineCap {
            case .butt: out.append(0)
            case .round: out.append(1)
            case .square: out.append(2)
            }
            switch style.lineJoin {
            case .miter: out.append(0)
            case .round: out.append(1)
            case .bevel: out.append(2)
            }
            out += [Double(style.dashPhase), Double(style.dash.count)]
            out += style.dash.map { Double($0) }
            add(elements)
        case .paint(let paint):
            out.append(3)
            add(paint)
        case .save:
            out.append(4)
        case .restore:
            out.append(5)
        case .scale(let x, let y):
            out += [6, x, y]
        }
    }
    return out
}
