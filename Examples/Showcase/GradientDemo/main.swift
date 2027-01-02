// Gradient rendering demo — doubles as reproducible render evidence for the GTK4
// LinearGradient fix. LinearGradient/RadialGradient share SwiftUI's inits, so this
// validates against real SwiftUI on macOS too.
#if os(macOS)
import SwiftUI
import MacExampleSupport
#else
import Foundation
import SwiftOpenUI
#if canImport(BackendGTK4)
import BackendGTK4
#endif
#if canImport(BackendWin32)
import BackendWin32
#endif
#if canImport(BackendWeb)
import BackendWeb
#endif
#endif

struct GradientDemoView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("LinearGradient — to right (blue→indigo)")
            LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing)
                .frame(height: 40)
            Text("LinearGradient — 135° (green→teal), rounded")
            LinearGradient(colors: [.green, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text("RadialGradient (orange→red)")
            RadialGradient(colors: [.orange, .red], center: .center, startRadius: 4, endRadius: 140)
                .frame(height: 80)
            Text("Canvas — conic ring, square of two linear gradients")
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let hues = Gradient(colors: (0...6).map {
                    Color(hue: Double($0) / 6, saturation: 1, brightness: 1)
                })
                let ring = CGRect(x: center.x - 70, y: center.y - 70, width: 140, height: 140)
                context.stroke(Path(ellipseIn: ring),
                               with: .conicGradient(hues, center: center, angle: .degrees(-90)),
                               lineWidth: 16)
                let square = CGRect(x: center.x - 40, y: center.y - 40, width: 80, height: 80)
                context.fill(Path(square), with: .linearGradient(
                    Gradient(colors: [.white, .blue]), startPoint: square.origin,
                    endPoint: CGPoint(x: square.origin.x + 80, y: square.origin.y)))
                context.fill(Path(square), with: .linearGradient(
                    Gradient(colors: [.black.opacity(0), .black]), startPoint: square.origin,
                    endPoint: CGPoint(x: square.origin.x, y: square.origin.y + 80)))
            }
            .frame(width: 160, height: 160)
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 500)
    }
}

struct GradientDemoApp: App {
    var body: some Scene { WindowGroup("Gradient Demo") { GradientDemoView() } }
}

#if os(macOS)
MacAppLauncher.run(GradientDemoApp.self)
#elseif canImport(BackendGTK4)
GTK4Backend().run(GradientDemoApp.self)
#elseif canImport(BackendWin32)
Win32Backend().run(GradientDemoApp.self)
#elseif canImport(BackendWeb)
WebBackend().run(GradientDemoApp.self)
#endif
