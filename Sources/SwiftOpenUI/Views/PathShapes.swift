import Foundation

extension Path {
    public init(_ callback: (inout Path) -> Void) {
        self.init()
        callback(&self)
    }

    public mutating func addArc(
        center: CGPoint, radius: CGFloat, startAngle: Angle, endAngle: Angle, clockwise: Bool
    ) {
        addArc(
            center: center, radius: radius,
            startAngle: CGFloat(startAngle.degrees * .pi / 180),
            endAngle: CGFloat(endAngle.degrees * .pi / 180),
            clockwise: clockwise
        )
    }
}

extension Path: Shape, PrimitiveView {
    public typealias Body = Never

    public var body: Never { fatalError() }

    public func path(in _: CGRect) -> Path { self }
}

public struct TrimmedShape<S: Shape>: Shape, PrimitiveView {
    public typealias Body = Never

    public let shape: S
    public let startFraction: CGFloat
    public let endFraction: CGFloat

    public var body: Never { fatalError() }

    public func path(in rect: CGRect) -> Path {
        shape.path(in: rect).trimmed(from: startFraction, to: endFraction)
    }
}

extension Shape {
    public func trim(from startFraction: CGFloat = 0, to endFraction: CGFloat = 1) -> TrimmedShape<Self> {
        TrimmedShape(shape: self, startFraction: startFraction, endFraction: endFraction)
    }

    public func stroke(style: StrokeStyle) -> StrokedShape<Self> {
        StrokedShape(shape: self, color: .primary, style: style, usesForegroundColor: true)
    }

    public func stroke(lineWidth: Double = 1) -> StrokedShape<Self> {
        stroke(style: StrokeStyle(lineWidth: lineWidth))
    }
}

extension Path {
    func trimmed(from startFraction: CGFloat, to endFraction: CGFloat) -> Path {
        let lines = polylines
        let total = lines.reduce(0) { sum, line in
            sum + zip(line, line.dropFirst()).reduce(0) { $0 + length($1.0, $1.1) }
        }
        let lower = max(0, min(1, startFraction)) * total
        let upper = max(0, min(1, endFraction)) * total
        var result = Path()
        var travelled: CGFloat = 0
        for line in lines {
            var isDrawing = false
            for (from, to) in zip(line, line.dropFirst()) {
                let size = length(from, to)
                let first = max(lower, travelled)
                let last = min(upper, travelled + size)
                if size > 0 && last > first {
                    if !isDrawing {
                        result.move(to: between(from, to, (first - travelled) / size))
                        isDrawing = true
                    }
                    result.addLine(to: between(from, to, (last - travelled) / size))
                }
                travelled += size
            }
        }
        return result
    }

    private var polylines: [[CGPoint]] {
        var lines: [[CGPoint]] = []
        var line: [CGPoint] = []
        func finish() {
            if line.count > 1 { lines.append(line) }
            line = []
        }
        func arc(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat, _ start: CGFloat, _ sweep: CGFloat) {
            let steps = max(1, Int((abs(sweep) / (2 * .pi) * 180).rounded(.up)))
            for step in 0...steps {
                let angle = start + sweep * CGFloat(step) / CGFloat(steps)
                line.append(CGPoint(x: center.x + rx * cos(angle), y: center.y + ry * sin(angle)))
            }
        }
        for element in elements {
            switch element {
            case .moveTo(let point):
                finish()
                line = [point]
            case .lineTo(let point):
                line.append(point)
            case .curve(let end, let first, let second):
                guard let start = line.last else { continue }
                for step in 1...32 {
                    let t = CGFloat(step) / 32
                    let a = between(between(start, first, t), between(first, second, t), t)
                    let b = between(between(first, second, t), between(second, end, t), t)
                    line.append(between(a, b, t))
                }
            case .arc(let center, let radius, let start, let end, let clockwise):
                arc(center, radius, radius, start, arcSweep(start, end, clockwise))
            case .ellipse(let center, let rx, let ry):
                finish()
                arc(center, rx, ry, 0, 2 * .pi)
                finish()
            case .closeSubpath:
                if let first = line.first { line.append(first) }
                finish()
            }
        }
        finish()
        return lines
    }

    private func arcSweep(_ start: CGFloat, _ end: CGFloat, _ clockwise: Bool) -> CGFloat {
        let turn = 2 * CGFloat.pi
        guard abs(end - start) > 1e-9 else { return 0 }
        let raw = clockwise ? start - end : end - start
        var rest = raw >= turn ? turn : raw.truncatingRemainder(dividingBy: turn)
        if rest < 0 { rest += turn }
        if rest < 1e-9 { rest = turn }
        return clockwise ? -rest : rest
    }

    private func between(_ from: CGPoint, _ to: CGPoint, _ fraction: CGFloat) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
    }

    private func length(_ from: CGPoint, _ to: CGPoint) -> CGFloat {
        let dx = to.x - from.x
        let dy = to.y - from.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
