#if os(macOS)
import AppKit
import SwiftUI

private extension StudioColor {
    var paint: Color {
        Color(hue: hue, saturation: saturation, brightness: brightness, opacity: alpha)
    }
}

private let spectrum = Gradient(colors: (0...6).map {
    Color(hue: Double($0) / 6, saturation: 1, brightness: 1)
})

private struct ColorWheel: View {
    let color: StudioColor
    let change: (StudioColor?) -> Void
    let commit: (StudioColor) -> Void

    private let centerOffset = 124.0
    private let radius = 112.0
    private let thickness = 18.0
    private let side = 140.0

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let ring = CGRect(x: center.x - radius, y: center.y - radius,
                              width: radius * 2, height: radius * 2)
            context.stroke(Path(ellipseIn: ring), with: .conicGradient(
                spectrum, center: center, angle: .degrees(-90)), lineWidth: thickness)

            let square = CGRect(x: center.x - side / 2, y: center.y - side / 2,
                                width: side, height: side)
            let topLeft = square.origin
            let hue = Color(hue: color.hue, saturation: 1, brightness: 1)
            context.fill(Path(square), with: .linearGradient(Gradient(colors: [.white, hue]),
                startPoint: topLeft, endPoint: CGPoint(x: square.maxX, y: square.minY)))
            context.fill(Path(square), with: .linearGradient(Gradient(colors: [.black.opacity(0), .black]),
                startPoint: topLeft, endPoint: CGPoint(x: square.minX, y: square.maxY)))

            func handle(_ point: CGPoint, _ r: Double) -> Path {
                Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
            }
            let angle = color.hue * 2 * .pi
            let outer = handle(CGPoint(x: center.x + radius * sin(angle),
                                       y: center.y - radius * cos(angle)), 8)
            let inner = handle(CGPoint(x: square.minX + color.saturation * side,
                                       y: square.maxY - color.brightness * side), 5)
            context.fill(outer, with: .color(hue))
            for path in [outer, inner] {
                context.stroke(path, with: .color(.black.opacity(0.45)), lineWidth: 3.5)
                context.stroke(path, with: .color(.white), lineWidth: 2)
            }
        }
        .frame(width: centerOffset * 2, height: centerOffset * 2)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { change(pick($0)) }
            .onEnded { if let result = pick($0) { commit(result) } })
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
            switch key.key {
            case .leftArrow: commit(color.shifted(-1.0 / 360))
            case .rightArrow: commit(color.shifted(1.0 / 360))
            case .upArrow: commit(Channel.brightness.setting(color.brightness + 0.01, in: color))
            case .downArrow: commit(Channel.brightness.setting(color.brightness - 0.01, in: color))
            default: return .ignored
            }
            return .handled
        }
        .accessibilityLabel("Color wheel")
        .accessibilityValue(color.hex)
    }

    // Keep the original control captured even if a drag crosses into the other one.
    private func pick(_ drag: DragGesture.Value) -> StudioColor? {
        let start = drag.startLocation
        let x = drag.location.x - centerOffset, y = drag.location.y - centerOffset
        let distance = hypot(start.x - centerOffset, start.y - centerOffset)
        var result = color
        if abs(distance - radius) <= thickness / 2 + 3 {
            if x != 0 || y != 0 {
                let turns = atan2(x, -y) / (2 * .pi)
                result.hue = turns - floor(turns)
            }
        } else if max(abs(start.x - centerOffset), abs(start.y - centerOffset)) <= side / 2 + 3 {
            result.saturation = min(1, max(0, 0.5 + x / side))
            result.brightness = min(1, max(0, 0.5 - y / side))
        } else { return nil }
        return result
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            for y in stride(from: 0, to: Int(size.height), by: 5) {
                for x in stride(from: 0, to: Int(size.width), by: 5) {
                    let light = ((x + y) / 5).isMultiple(of: 2)
                    context.fill(Path(CGRect(x: x, y: y, width: 5, height: 5)),
                                 with: .color(Color(white: light ? 0.88 : 0.64)))
                }
            }
        }
    }
}

private struct ChannelTrack: View {
    let channel: Channel
    let color: StudioColor
    let change: (StudioColor) -> Void
    let commit: (StudioColor) -> Void

    private var gradient: Gradient {
        if channel == .hue { return spectrum }
        var base = color
        base.alpha = 1
        return Gradient(colors: [channel.setting(0, in: base).paint, channel.setting(1, in: base).paint])
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - 10
            ZStack(alignment: .leading) {
                LinearGradient(gradient: gradient, startPoint: .leading, endPoint: .trailing)
                    .background { if channel == .alpha { Checkerboard() } }
                    .frame(width: width, height: 10)
                    .clipShape(Capsule())
                    .padding(.horizontal, 5)
                Circle().fill(.white).frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
                    .offset(x: width * channel.fraction(color) - 1)
            }
            .frame(height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { change(channel.setting(($0.location.x - 5) / width, in: color)) }
                .onEnded { commit(channel.setting(($0.location.x - 5) / width, in: color)) })
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel(String(describing: channel))
        .accessibilityValue("\(Int((channel.fraction(color) * channel.scale).rounded()))\(channel.suffix)")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 : -1.0
            commit(channel.setting(channel.fraction(color) + step / channel.scale, in: color))
        }
    }
}

private struct ValueField: View {
    let label: String
    let value: String
    let submit: (String) -> Bool
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: Binding(get: { draft ?? value }, set: { draft = $0 }))
            .textFieldStyle(.plain)
            .monospacedDigit()
            .focused($focused)
            .onSubmit {
                guard let draft else { focused = false; return }
                if submit(draft) {
                    self.draft = nil
                    focused = false
                } else { NSSound.beep() }
            }
            .onExitCommand { draft = nil; focused = false }
            .onChange(of: value) { _, _ in draft = nil }
            .onChange(of: focused) { _, active in
                if !active { draft = nil }
            }
            .accessibilityHint("Press Return to apply, Escape to cancel")
    }
}

struct ColorStudioView: View {
    @State private var palette = StudioPalette()
    @State private var preview: StudioColor?
    @State private var rgb = false
    @State private var copied: String?

    private var color: StudioColor { preview ?? palette.current }
    private var channels: [Channel] {
        rgb ? [.red, .green, .blue, .alpha] : [.hue, .saturation, .brightness, .alpha]
    }

    private func commit(_ value: StudioColor) {
        preview = nil
        palette.commit(value)
    }

    var body: some View {
        VStack(spacing: 0) {
            ColorWheel(color: color, change: { preview = $0 }, commit: commit)
                .padding(.vertical, 8)
            controls.padding(.bottom, 10)
            Divider()
            VStack(spacing: 3) {
                ForEach(channels, id: \.self) { channel in
                    channelRow(channel)
                }
            }.padding(.vertical, 10)
            Divider()
            VStack(spacing: 10) {
                paletteRow("Harmony", colors: color.harmony)
                paletteRow("Recent", colors: palette.recent)
            }.padding(.vertical, 13)
        }
        .padding(.horizontal, 16)
        .frame(width: 360)
        .background(Color(white: 0.105))
        .preferredColorScheme(.dark)
        .task(id: copied) {
            guard copied != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.2))
                copied = nil
            } catch { return }
        }
    }

    private func chip(_ sample: StudioColor) -> some View {
        sample.paint
            .background { if sample.alpha < 1 { Checkerboard() } }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(.white.opacity(0.15), lineWidth: 0.75))
    }

    private var controls: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                Button { commit(palette.previous) } label: {
                    chip(palette.previous).frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .help("Restore previous color")
                .accessibilityLabel("Restore previous color \(palette.previous.hex)")
                chip(color).frame(width: 34, height: 34)
                    .offset(x: 14, y: 12)
                    .allowsHitTesting(false)
            }.frame(width: 48, height: 46, alignment: .topLeading)

            HStack(spacing: 4) {
                ValueField(label: "Hex color", value: color.hex) { text in
                    guard let result = color.parsing(text) else { return false }
                    commit(result)
                    return true
                }.help("Enter RRGGBB or RRGGBBAA and press Return")
                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    if board.setString(color.hex, forType: .string) { copied = color.hex }
                } label: {
                    Image(systemName: copied == color.hex ? "checkmark" : "doc.on.doc")
                        .frame(width: 18, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy hex color")
                .help("Copy \(color.hex)")
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.white.opacity(0.18)))

            Picker("Color model", selection: $rgb) {
                Text("HSB").tag(false)
                Text("RGB").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 112)
        }
    }

    private func channelRow(_ channel: Channel) -> some View {
        let number = Int((channel.fraction(color) * channel.scale).rounded())
        return HStack(spacing: 10) {
            Text(channel.label).fontWeight(.medium).frame(width: 12)
            ChannelTrack(channel: channel, color: color, change: { preview = $0 }, commit: commit)
            ValueField(label: String(describing: channel), value: "\(number)\(channel.suffix)") { text in
                let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: " %°"))
                guard let n = Double(digits), (0...channel.scale).contains(n) else { return false }
                commit(channel.setting(n / channel.scale, in: color))
                return true
            }
            .multilineTextAlignment(.center)
            .frame(width: 48, height: 22)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.16)))
        }
    }

    private func paletteRow(_ name: String, colors: [StudioColor]) -> some View {
        HStack(spacing: 7) {
            Text(name).frame(width: 60, alignment: .leading)
            ForEach(colors.indices, id: \.self) { i in
                if colors.count == 5 && i == 2 { Divider().frame(height: 21).padding(.horizontal, 4) }
                Button { commit(colors[i]) } label: {
                    chip(colors[i]).frame(height: 26)
                }
                .buttonStyle(.plain)
                .help(colors[i].hex)
                .accessibilityLabel("\(name) \(colors[i].hex)")
            }
        }
    }
}
#endif
