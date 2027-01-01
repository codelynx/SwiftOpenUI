import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Of two text settings the inner one wins (#644)
//
// A text modifier sets up widgets that exist already, so an outer one comes
// last. Each widget therefore keeps which settings a modifier has decided, and
// one further out leaves those alone. What CSS inheritance decides wrongly for
// fonts is decided by the font and weight around, in the environment.

/// The text settings of a widget that are decided.
struct GTKTextSettings: OptionSet {
    let rawValue: Int
    static let fontSize = Self(rawValue: 1 << 0)
    static let fontWeight = Self(rawValue: 1 << 1)
    static let lineLimit = Self(rawValue: 1 << 2)
    /// The one line of a button's title: a limit of 1 may still cut it.
    static let titleLine = Self(rawValue: 1 << 3)
    static let lineSpacing = Self(rawValue: 1 << 4)
    static let truncation = Self(rawValue: 1 << 5)
    static let alignment = Self(rawValue: 1 << 6)
    static let textCase = Self(rawValue: 1 << 7)
    static let underline = Self(rawValue: 1 << 8)
    static let strikethrough = Self(rawValue: 1 << 9)

    private static let key = "swiftopenui-text-settings"

    static func of(_ widget: UnsafeMutablePointer<GtkWidget>) -> Self {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        return Self(rawValue: Int(bitPattern: g_object_get_data(object, key)))
    }

    /// Decide these settings of `widget`. False if one of them, or of
    /// `others`, is decided already; then nothing changes.
    func decide(on widget: UnsafeMutablePointer<GtkWidget>, unless others: Self = []) -> Bool {
        let decided = Self.of(widget)
        guard decided.isDisjoint(with: union(others)) else { return false }
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        g_object_set_data(object, Self.key, gpointer(bitPattern: decided.union(self).rawValue))
        return true
    }
}

/// The font and weight set around a view.
struct GTKFontAround {
    var font: Font?
    /// Of `.bold()` or `.fontWeight(_:)`. It is used for any font, as in
    /// `.font(.headline).fontWeight(.light)`.
    var weight: Int?
}

private struct GTKFontAroundKey: EnvironmentKey {
    static let defaultValue = GTKFontAround()
}

extension EnvironmentValues {
    var gtkFontAround: GTKFontAround {
        get { self[GTKFontAroundKey.self] }
        set { self[GTKFontAroundKey.self] = newValue }
    }
}

/// Render `content` with `change` made to the font around it.
private func gtkRender(_ content: some View, _ change: (inout GTKFontAround) -> Void) -> UnsafeMutablePointer<GtkWidget> {
    let previous = getCurrentEnvironment()
    var environment = previous
    change(&environment.gtkFontAround)
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return widgetFromOpaque(gtkRenderView(content))
}

/// Render `content` in `font`.
func gtkRender(_ content: some View, in font: Font) -> UnsafeMutablePointer<GtkWidget> {
    let around = getCurrentEnvironment().gtkFontAround
    let widget = gtkRender(content) { $0.font = font }
    let css = gtkFontCSS(font, in: around)
    if let size = css.size, GTKTextSettings.fontSize.decide(on: widget) { applyCSSToWidget(widget, properties: size) }
    if let weight = css.weight, GTKTextSettings.fontWeight.decide(on: widget) { applyCSSToWidget(widget, properties: weight) }
    return widget
}

/// Render `content` in `weight`, as in CSS.
func gtkRender(_ content: some View, weight: Int) -> UnsafeMutablePointer<GtkWidget> {
    let widget = gtkRender(content) { $0.weight = weight }
    if GTKTextSettings.fontWeight.decide(on: widget) { applyCSSToWidget(widget, properties: "font-weight: \(weight);") }
    return widget
}

/// CSS for `.font(_:)`. A font changed in place takes a full rebuild
/// (`.fontStyle` isn't a narrow intent), so this is the only mapping.
///
/// A font has a weight of its own: bold for `.headline` (semibold in
/// SwiftUI), the one it is made with for `.system(size:weight:)` and
/// `.weight(_:)`, else regular. A `.bold()` or `.fontWeight(_:)`, in or
/// around the font, replaces it.
///
/// In another font it replaces what it would inherit from that: a headline
/// takes the size of a text without a font, and a regular font in a bold one
/// isn't bold. Else a regular font sets no weight, and a headline no size.
func gtkFontCSS(_ font: Font, in around: GTKFontAround = GTKFontAround()) -> (size: String?, weight: String?) {
    let size = font == .headline ? (around.font == nil ? nil : "1rem") : "\(Int(gtkFontPixelSize(font)))px"
    let regular = gtkCSSWeight(.regular)
    let weight = gtkOwnWeight(font), inherited = around.font.map(gtkOwnWeight) ?? regular
    return (size.map { "font-size: \($0);" },
            weight == regular && inherited == regular ? nil : "font-weight: \(around.weight ?? weight);")
}

/// The weight of `font` without a `.bold()` or `.fontWeight(_:)`, as in CSS.
private func gtkOwnWeight(_ font: Font) -> Int {
    switch font {
    case .headline: gtkCSSWeight(.bold)
    case .custom(_, let weight, _): gtkCSSWeight(weight)
    default: gtkCSSWeight(.regular)
    }
}

func gtkCSSWeight(_ weight: FontWeight) -> Int {
    switch weight {
    case .ultraLight: 100
    case .thin: 200
    case .light: 300
    case .regular: 400
    case .medium: 500
    case .semibold: 600
    case .bold: 700
    case .heavy: 800
    case .black: 900
    }
}
