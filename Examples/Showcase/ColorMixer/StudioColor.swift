import Foundation

/// Normalized HSV and alpha. Keeping hue independently lets a gray pick regain its color.
struct StudioColor: Equatable {
    var hue: Double
    var saturation: Double
    var brightness: Double
    var alpha: Double

    init(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
        self.alpha = alpha
    }

    init(rgb: Int, alpha: Double = 1, preserving old: StudioColor? = nil) {
        let r = Double((rgb >> 16) & 255) / 255
        let g = Double((rgb >> 8) & 255) / 255
        let b = Double(rgb & 255) / 255
        let high = max(r, g, b)
        let delta = high - min(r, g, b)
        brightness = high
        saturation = high == 0 ? old?.saturation ?? 0 : delta / high
        self.alpha = alpha
        if delta == 0 {
            hue = old?.hue ?? 0
        } else {
            let sector: Double
            if high == r { sector = (g - b) / delta }
            else if high == g { sector = (b - r) / delta + 2 }
            else { sector = (r - g) / delta + 4 }
            hue = sector / 6 + (sector < 0 ? 1 : 0)
        }
    }

    var rgb: Int {
        func byte(_ offset: Double) -> Int {
            let k = (offset + hue * 6).truncatingRemainder(dividingBy: 6)
            let level = brightness * (1 - saturation * max(0, min(k, 4 - k, 1)))
            return Int((level * 255).rounded())
        }
        return byte(5) << 16 | byte(3) << 8 | byte(1)
    }

    var hex: String {
        let base = String(format: "#%06X", rgb)
        return alpha < 1 ? base + String(format: "%02X", Int((alpha * 255).rounded())) : base
    }

    func parsing(_ input: String) -> StudioColor? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "#" { text.removeFirst() }
        guard [6, 8].contains(text.count), text.allSatisfy({ $0.isHexDigit }),
              let value = Int(text, radix: 16) else { return nil }
        if text.count == 6 { return StudioColor(rgb: value, preserving: self) }
        return StudioColor(rgb: value >> 8, alpha: Double(value & 255) / 255, preserving: self)
    }

    func shifted(_ turns: Double) -> StudioColor {
        var result = self
        result.hue = hue + turns - floor(hue + turns)
        return result
    }

    var harmony: [StudioColor] {
        [0.5, 5.0/12, -1.0/12, 0, 1.0/12].map(shifted)
    }
}

enum Channel: String {
    case hue, saturation, brightness, alpha, red, green, blue

    var label: String { rawValue.prefix(1).uppercased() }

    var scale: Double {
        switch self {
        case .hue: return 360
        case .red, .green, .blue: return 255
        default: return 100
        }
    }

    var suffix: String { scale == 360 ? "°" : scale == 100 ? "%" : "" }

    private var shift: Int { self == .red ? 16 : self == .green ? 8 : 0 }

    func fraction(_ color: StudioColor) -> Double {
        switch self {
        case .hue: return color.hue
        case .saturation: return color.saturation
        case .brightness: return color.brightness
        case .alpha: return color.alpha
        default: return Double((color.rgb >> shift) & 255) / 255
        }
    }

    func setting(_ fraction: Double, in color: StudioColor) -> StudioColor {
        var c = color
        let value = min(1, max(0, fraction))
        switch self {
        case .hue: c.hue = value
        case .saturation: c.saturation = value
        case .brightness: c.brightness = value
        case .alpha: c.alpha = value
        default:
            let rgb = (c.rgb & ~(255 << shift)) | (Int((value * 255).rounded()) << shift)
            c = StudioColor(rgb: rgb, alpha: color.alpha, preserving: color)
        }
        return c
    }
}

struct StudioPalette {
    var current = StudioColor(rgb: 0x50A0DC)
    private(set) var previous = StudioColor(rgb: 0xED8069)
    private(set) var recent = [0x355C82, 0x70A3A0, 0x829A51, 0xEBC35D, 0xD47665, 0x89769D, 0x939DCB, 0xEEE3D5]
        .map { StudioColor(rgb: $0) }

    /// Record one color per completed interaction, never the intermediate drag samples.
    mutating func commit(_ color: StudioColor) {
        guard color != current else { return }
        previous = current
        recent.removeAll { $0.hex == current.hex }
        recent.insert(current, at: 0)
        recent = Array(recent.prefix(8))
        current = color
    }
}
