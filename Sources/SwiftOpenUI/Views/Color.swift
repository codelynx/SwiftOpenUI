/// A color value for use with `.foregroundColor()`, `.background()`, `.border()`.
///
/// Supports hex strings, fractional RGB components (0.0–1.0, as in SwiftUI),
/// and an `.opacity()` modifier.
public struct Color: Equatable, View, PrimitiveView {
    public typealias Body = Never

    /// Red component (0.0–1.0).
    public let red: Double
    /// Green component (0.0–1.0).
    public let green: Double
    /// Blue component (0.0–1.0).
    public let blue: Double
    /// Alpha component (0.0–1.0).
    public let alpha: Double

    public var body: Never { fatalError("Color is a primitive view") }

    /// Create a color from fractional RGBA components (0.0–1.0).
    public init(red: Double, green: Double, blue: Double, opacity: Double = 1.0) {
        self.red = Self.clamp01(red)
        self.green = Self.clamp01(green)
        self.blue = Self.clamp01(blue)
        self.alpha = Self.clamp01(opacity)
    }

    /// Create a gray: 0.0 is black, 1.0 is white.
    public init(white: Double, opacity: Double = 1.0) {
        self.init(red: white, green: white, blue: white, opacity: opacity)
    }

    /// Create a color from a hex string (e.g., "#FF0000" or "#FF000080").
    public init(hex: String) {
        let hex = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt64(hex, radix: 16) ?? 0

        if hex.count == 8 {
            self.red = Double((value >> 24) & 0xFF) / 255.0
            self.green = Double((value >> 16) & 0xFF) / 255.0
            self.blue = Double((value >> 8) & 0xFF) / 255.0
            self.alpha = Double(value & 0xFF) / 255.0
        } else {
            self.red = Double((value >> 16) & 0xFF) / 255.0
            self.green = Double((value >> 8) & 0xFF) / 255.0
            self.blue = Double(value & 0xFF) / 255.0
            self.alpha = 1.0
        }
    }

    /// Create a color from HSB components, each 0.0–1.0 as in SwiftUI
    /// (a hue of 0 and 1 are both red). Values outside 0...1 clamp.
    public init(hue: Double, saturation: Double, brightness: Double, opacity: Double = 1.0) {
        let h = Self.clamp01(hue) * 360
        let s = Self.clamp01(saturation)
        let b = Self.clamp01(brightness)

        let c = b * s
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = b - c

        let r1, g1, b1: Double
        switch h {
        case 0..<60:    (r1, g1, b1) = (c, x, 0)
        case 60..<120:  (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default:        (r1, g1, b1) = (c, 0, x)
        }

        self.red = Self.clamp01(r1 + m)
        self.green = Self.clamp01(g1 + m)
        self.blue = Self.clamp01(b1 + m)
        self.alpha = Self.clamp01(opacity)
    }

    /// Return a new color with the given opacity (0.0–1.0).
    public func opacity(_ value: Double) -> Color {
        Color(red: red, green: green, blue: blue, opacity: value)
    }

    // MARK: - Named colors

    public static let red = Color(red: 1.0, green: 0.0, blue: 0.0)
    public static let green = Color(red: 0.0, green: 0.667, blue: 0.0)
    public static let blue = Color(red: 0.0, green: 0.0, blue: 1.0)
    public static let orange = Color(red: 1.0, green: 0.533, blue: 0.0)
    public static let purple = Color(red: 0.533, green: 0.0, blue: 0.533)
    public static let yellow = Color(red: 1.0, green: 0.8, blue: 0.0)
    public static let cyan = Color(red: 0.0, green: 0.8, blue: 0.8)
    public static let gray = Color(red: 0.533, green: 0.533, blue: 0.533)
    public static let white = Color(red: 1.0, green: 1.0, blue: 1.0)
    public static let black = Color(red: 0.0, green: 0.0, blue: 0.0)
    public static let clear = Color(red: 0.0, green: 0.0, blue: 0.0, opacity: 0.0)
    public static let pink = Color(red: 1.0, green: 0.176, blue: 0.333)
    public static let brown = Color(red: 0.635, green: 0.518, blue: 0.369)
    public static let mint = Color(red: 0.0, green: 0.780, blue: 0.745)
    public static let teal = Color(red: 0.188, green: 0.690, blue: 0.780)
    public static let indigo = Color(red: 0.345, green: 0.337, blue: 0.839)

    public static let primary = Color.black
    public static let secondary = Color.gray
    /// Hierarchical shades (SwiftUI: HierarchicalShapeStyle; approximated as
    /// flat colors — `.foregroundStyle(.tertiary)` resolves here).
    public static let tertiary = Color(red: 0.60, green: 0.60, blue: 0.62)
    public static let quaternary = Color(red: 0.92, green: 0.92, blue: 0.94)

    // MARK: - Helpers

    /// Hex string representation (e.g., "#FF0000").
    public var hex: String {
        let r = Int(red * 255)
        let g = Int(green * 255)
        let b = Int(blue * 255)
        if alpha < 1.0 {
            let a = Int(alpha * 255)
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func clamp01(_ v: Double) -> Double { min(max(v, 0), 1) }
}
