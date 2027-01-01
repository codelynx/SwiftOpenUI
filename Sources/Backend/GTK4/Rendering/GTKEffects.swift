import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Two visual effects of one kind on a view both apply (#645)
//
// An effect modifier styles the widget its content has already, and CSS set
// later replaces what is there. So each widget keeps the effects it has, and
// a modifier further out sets both together.

/// The effects on one widget. Of each list, the innermost is first.
private final class GTKEffects {
    var opacity: Double?
    var transforms: [GTKTransform] = []
    var shadows: [String] = []
    var blurs: [String] = []
    var borders: [(color: String, width: Double)] = []
    var cornerRadius: Double?
    var background: Color?
    /// Something since `background` that a background further out isn't
    /// subject to, such as a corner radius.
    var isBackgroundEnclosed = false
    /// The widget is a box for a second background (`gtkAddBackground`).
    var isBox = false

    private static let key = "swiftopenui-effects"

    static func of(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKEffects {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if let raw = g_object_get_data(object, key) {
            return Unmanaged<GTKEffects>.fromOpaque(raw).takeUnretainedValue()
        }
        let effects = GTKEffects()
        g_object_set_data_full(object, key, Unmanaged.passRetained(effects).toOpaque()) { raw in
            Unmanaged<GTKEffects>.fromOpaque(raw!).release()
        }
        return effects
    }
}

/// `.opacity(_:)`: two multiply.
func gtkAddOpacity(_ opacity: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    // GTK keeps an opacity in 8 bits. Without one set here it is 1, or 0 for `.hidden()`.
    let product = (effects.opacity ?? gtk_widget_get_opacity(widget)) * min(max(opacity, 0), 1)
    effects.opacity = product
    effects.isBackgroundEnclosed = true
    gtk_widget_set_opacity(widget, product)
}

/// `.shadow(...)`: both are drawn, the inner one on top.
func gtkAddShadow(_ shadow: String, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    effects.shadows.append(shadow)
    // Unlike in CSS, GTK draws the last one on top.
    applyCSSToWidget(widget, properties: "box-shadow: \(effects.shadows.reversed().joined(separator: ", "));")
}

/// `.blur(radius:)`: the second blurs the blurred view.
func gtkAddBlur(radius: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    // Also for 0, so that a background further out has its box for any radius.
    effects.isBackgroundEnclosed = true
    guard radius > 0 else { return }
    effects.blurs.append("blur(\(radius)px)")
    applyCSSToWidget(widget, properties: "filter: \(effects.blurs.joined(separator: " "));")
}

/// `.border(_:width:)`: each is drawn inside the edge, the outer one on top,
/// so a wider one further in shows inside it.
func gtkAddBorder(color: String, width: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    let hadOutline = effects.borders.count > 1
    effects.borders.removeAll { $0.width <= width }
    effects.borders.append((color, width))
    let widest = effects.borders[0]
    var css = "border: \(widest.width)px solid \(widest.color);"
    if effects.borders.count > 1 {
        css += " outline: \(width)px solid \(color); outline-offset: -\(width)px;"
    } else if hadOutline {
        css += " outline: none;"
    }
    applyCSSToWidget(widget, properties: css)
}

/// `.cornerRadius(_:)`: both clip, so the larger one shows.
func gtkAddCornerRadius(_ radius: Double, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    let larger = max(effects.cornerRadius ?? radius, radius)
    effects.cornerRadius = larger
    effects.isBackgroundEnclosed = true
    applyCSSToWidget(widget, properties: "border-radius: \(Int(larger))px;")
    // The background of the view in the box has corners of its own.
    if effects.isBox { gtk_widget_set_overflow(widget, GTK_OVERFLOW_HIDDEN) }
}

/// One transform modifier.
enum GTKTransform: Equatable {
    case offset(x: Double, y: Double)
    case scale(x: Double, y: Double)
    case rotation(degrees: Double)

    fileprivate var css: String {
        switch self {
        case .offset(let x, let y): "translate(\(x)px, \(y)px)"
        case .scale(let x, let y): "scale(\(x), \(y))"
        case .rotation(let degrees): "rotate(\(degrees)deg)"
        }
    }

    /// This one and `outer` in one, if they are of a kind.
    fileprivate func merged(with outer: GTKTransform) -> GTKTransform? {
        switch (self, outer) {
        case (.offset(let x, let y), .offset(let dx, let dy)): .offset(x: x + dx, y: y + dy)
        case (.scale(let x, let y), .scale(let fx, let fy)): .scale(x: x * fx, y: y * fy)
        case (.rotation(let a), .rotation(let b)): .rotation(degrees: a + b)
        default: nil
        }
    }
}

/// `.offset`, `.rotationEffect` and `.scaleEffect`: each applies to the result
/// of those further in.
func gtkAddTransform(_ transform: GTKTransform, to widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    effects.isBackgroundEnclosed = true
    if let merged = effects.transforms.last?.merged(with: transform) {
        effects.transforms[effects.transforms.count - 1] = merged
    } else {
        effects.transforms.append(transform)
    }
    applyCSSToWidget(widget, properties: gtkTransformCSS(effects.transforms))
}

/// The transforms of `widget`, the innermost first.
func gtkTransforms(of widget: UnsafeMutablePointer<GtkWidget>) -> [GTKTransform] { GTKEffects.of(widget).transforms }

/// In CSS the outermost is first. They are around the middle of the widget's
/// own place, as in SwiftUI. One that changes nothing is there too: an
/// animation goes from each to the one in its position.
func gtkTransformCSS(_ transforms: [GTKTransform]) -> String {
    "transform: \(transforms.reversed().map(\.css).joined(separator: " "));"
}

/// `.background(_:)` with a color: the inner one covers the outer one. Returns
/// the widget that has it: a box around `widget` if the inner background
/// doesn't fill the outer one's place, as with a corner radius between them.
func gtkAddBackground(_ color: Color, to widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget> {
    var (result, shown) = (widget, color)
    let effects = GTKEffects.of(widget)
    if let inner = effects.background {
        if effects.isBackgroundEnclosed {
            result = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
            if gtk_widget_get_hexpand(widget) != 0 { gtk_widget_set_hexpand(result, 1) }
            if gtk_widget_get_vexpand(widget) != 0 { gtk_widget_set_vexpand(result, 1) }
            gtk_widget_set_halign(result, gtk_widget_get_halign(widget))
            gtk_widget_set_valign(result, gtk_widget_get_valign(widget))
            gtkMarkLayoutTraitsPassthrough(result)
            gtkMarkSpacingEdge(result, .passthrough)
            gtk_box_append(boxPointer(result), widget)
            GTKEffects.of(result).isBox = true
        } else {
            shown = inner.gtkOver(color)
        }
    }
    let outer = GTKEffects.of(result)
    outer.background = shown
    outer.isBackgroundEnclosed = false
    applyCSSToWidget(result, properties: "background-color: \(shown.hex);")
    return result
}

/// Record a background that `widget` is made with: a filled shape.
func gtkRecordBackground(_ color: Color, rounded: Bool, of widget: UnsafeMutablePointer<GtkWidget>) {
    let effects = GTKEffects.of(widget)
    effects.background = color
    effects.isBackgroundEnclosed = rounded
}

private extension Color {
    /// This color drawn over `other`.
    func gtkOver(_ other: Color) -> Color {
        let rest = other.alpha * (1 - alpha), sum = alpha + rest
        guard alpha < 1, sum > 0 else { return self }
        func mix(_ a: Double, _ b: Double) -> Double { (a * alpha + b * rest) / sum }
        return Color(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue), opacity: sum)
    }
}

// MARK: - Animations

/// Whether a rebuild animates a widget's transforms from `old` to `new`; an
/// opacity isn't animated. With other modifiers, or none, it isn't the same
/// view, so it is in its new place at once.
func gtkAnimates(from old: [GTKTransform], to new: [GTKTransform]) -> Bool {
    old != new && old.count == new.count && zip(old, new).allSatisfy { $0.merged(with: $1) != nil }
}

/// The widgets with the effects of the view that `widget` shows, innermost
/// first: the view in a box for a second background has effects of its own.
func gtkAnimatableWidgets(of widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
    var widgets = [widget]
    while GTKEffects.of(widgets[0]).isBox, let child = gtk_widget_get_first_child(widgets[0]) { widgets.insert(child, at: 0) }
    return widgets
}
