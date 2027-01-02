import Foundation
import SwiftOpenUI

/// Canvas and DragGesture: a hue ring to turn, and a sheet to draw on.
struct AndroidCanvasDemo: View {
    @State var hue = 0.57
    @State var lines: [[CGPoint]] = []

    private let side = 220.0

    var body: some View {
        VStack(spacing: 12) {
            Text("Canvas + DragGesture").font(.title)
            Canvas { context, size in drawRing(context, size) }
                .frame(width: side, height: side)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let angle = atan2(value.location.y - side / 2, value.location.x - side / 2)
                    hue = (angle / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
                })
            Text("Hue \(Int((hue * 360).rounded()))°")
            Canvas { context, size in drawLines(context, size) }
                .frame(width: 300, height: 220)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let point = CGPoint(x: value.location.x, y: value.location.y)
                    if value.translation.width == 0, value.translation.height == 0 { lines.append([]) }
                    if !lines.isEmpty { lines[lines.count - 1].append(point) }
                })
            Button("Clear") { lines = [] }
        }
        .padding()
    }

    private func square(around center: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(origin: CGPoint(x: center.x - radius, y: center.y - radius),
               size: CGSize(width: radius * 2, height: radius * 2))
    }

    private func drawRing(_ context: DrawingContext, _ size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = size.width / 2 - 14
        let hues = Gradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) })
        context.stroke(Path(ellipseIn: square(around: center, radius)),
                       with: .conicGradient(hues, center: center), lineWidth: 24)

        let square = self.square(around: center, 50)
        context.fill(Path(square), with: .linearGradient(
            Gradient(colors: [.white, Color(hue: hue, saturation: 1, brightness: 1)]),
            startPoint: square.origin, endPoint: CGPoint(x: square.origin.x + 100, y: square.origin.y)))
        context.fill(Path(square), with: .linearGradient(
            Gradient(colors: [.black.opacity(0), .black]),
            startPoint: square.origin, endPoint: CGPoint(x: square.origin.x, y: square.origin.y + 100)))

        let knob = CGPoint(x: center.x + radius * CGFloat(cos(hue * 2 * .pi)),
                           y: center.y + radius * CGFloat(sin(hue * 2 * .pi)))
        context.stroke(Path(ellipseIn: self.square(around: knob, 10)), with: .color(.white), lineWidth: 3)
    }

    private func drawLines(_ context: DrawingContext, _ size: CGSize) {
        context.setColor(r: 0.94, g: 0.94, b: 0.96)
        context.paint()
        var dashed = Path()
        dashed.addRoundedRect(in: CGRect(origin: CGPoint(x: 6, y: 6), size: CGSize(width: size.width - 12, height: size.height - 12)),
                              cornerRadius: 16)
        context.stroke(dashed, with: .color(.gray), style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
        for line in lines {
            var path = Path()
            path.move(to: line[0])
            for point in line.dropFirst() { path.addLine(to: point) }
            context.stroke(path, with: .color(Color(hue: hue, saturation: 1, brightness: 0.8)),
                           style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        }
    }
}
