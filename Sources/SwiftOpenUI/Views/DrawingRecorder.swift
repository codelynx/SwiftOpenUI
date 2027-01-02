import Foundation

/// One thing a `Canvas` draws, for a backend that gets the drawing as a list
/// instead of making the calls itself.
public enum DrawingCommand {
    case fill([PathElement], ShadingPaint)
    case stroke([PathElement], ShadingPaint, StrokeStyle)
    /// Paint all of the canvas.
    case paint(ShadingPaint)
    /// Save and restore the scale.
    case save
    case restore
    case scale(x: Double, y: Double)
}

/// Records what a `Canvas` draws. It takes the calls of a backend's
/// `DrawingContext`, and each command says all it needs: its path, color and
/// line style.
public final class DrawingRecorder {
    public private(set) var commands: [DrawingCommand] = []

    private struct State {
        var paint = ShadingPaint.color(Color(red: 0, green: 0, blue: 0))
        var style = StrokeStyle()
    }

    private var state = State()
    private var saved: [State] = []
    /// The path of `moveTo`, `lineTo` and so on, until a stroke or fill.
    private var path = Path()

    public init() {}

    // MARK: - Style

    public func setColor(r: Double, g: Double, b: Double, a: Double = 1) {
        state.paint = .color(Color(red: r, green: g, blue: b, opacity: a))
    }

    public func setLineWidth(_ width: Double) { state.style.lineWidth = CGFloat(width) }
    public func setLineCap(_ cap: LineCap) { state.style.lineCap = cap }
    public func setLineJoin(_ join: LineJoin) { state.style.lineJoin = join }

    // MARK: - Current path

    public func moveTo(x: Double, y: Double) { path.move(to: CGPoint(x: x, y: y)) }
    public func lineTo(x: Double, y: Double) { path.addLine(to: CGPoint(x: x, y: y)) }

    public func rectangle(x: Double, y: Double, width: Double, height: Double) {
        path.addRect(CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height)))
    }

    public func arc(centerX: Double, centerY: Double, radius: Double, startAngle: Double, endAngle: Double) {
        path.addArc(center: CGPoint(x: centerX, y: centerY), radius: CGFloat(radius),
                    startAngle: CGFloat(startAngle), endAngle: CGFloat(endAngle), clockwise: false)
    }

    /// Draw the current path, and start a new one.
    public func stroke() {
        addStroke(path, state.style)
        path = Path()
    }

    public func fill() {
        addFill(path)
        path = Path()
    }

    public func paint() {
        commands.append(.paint(state.paint))
    }

    // MARK: - Paths

    /// As on the other backends, the shading and the line style stay for the
    /// calls after it, except for the dash.
    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle) {
        guard setPaint(shading) else { return }
        state.style = style
        addStroke(path, style)
        state.style.dash = []
        state.style.dashPhase = 0
        self.path = Path()
    }

    public func fill(_ path: Path, with shading: Shading) {
        guard setPaint(shading) else { return }
        addFill(path)
        self.path = Path()
    }

    // MARK: - State

    public func save() {
        saved.append(state)
        commands.append(.save)
    }

    public func restore() {
        guard let last = saved.popLast() else { return }
        state = last
        commands.append(.restore)
    }

    public func scale(x: Double, y: Double) { commands.append(.scale(x: x, y: y)) }

    // MARK: - Adding

    private func setPaint(_ shading: Shading) -> Bool {
        let paint = shading.paint
        if case .nothing = paint { return false }
        state.paint = paint
        return true
    }

    private func addFill(_ path: Path) {
        if !path.isEmpty { commands.append(.fill(path.elements, state.paint)) }
    }

    private func addStroke(_ path: Path, _ style: StrokeStyle) {
        if !path.isEmpty, style.lineWidth > 0 { commands.append(.stroke(path.elements, state.paint, style)) }
    }
}

extension PathElement {
    /// The signed sweep of an arc from `start` to `end` in radians, as SwiftUI
    /// draws it (measured on macOS, #692): negative when `clockwise`, in
    /// y-down coordinates.
    /// - An end a full turn or more from the start in the direction asked is a
    ///   full circle (0 → 540°; clockwise 0 → -540°, 540 → 0°).
    /// - Otherwise what is left after whole turns counts, and nothing left is a
    ///   full circle (0 → 360°, 360 → 0°, 0 → 720° clockwise).
    /// - Equal angles draw nothing.
    /// Angles a rounding apart count as equal (30° → 390° in radians).
    public static func arcSweep(from start: Double, to end: Double, clockwise: Bool) -> Double {
        let turn = 2 * Double.pi
        let tolerance = 1e-9 * max(1, abs(start), abs(end))
        guard abs(end - start) > tolerance else { return 0 }
        let raw = clockwise ? start - end : end - start
        if raw >= turn - tolerance { return clockwise ? -turn : turn }
        var rest = raw.truncatingRemainder(dividingBy: turn)
        if rest < 0 { rest += turn }
        if rest <= tolerance || rest >= turn - tolerance { rest = turn }
        return clockwise ? -rest : rest
    }
}
