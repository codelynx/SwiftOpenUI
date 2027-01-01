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

/// `.offset`, `.rotationEffect` and `.scaleEffect`: two of a kind add up, or
/// multiply. They are kept on the widget for animations.
func gtkAddTransform(offsetX: Double? = nil, offsetY: Double? = nil, scaleX: Double? = nil, scaleY: Double? = nil,
                     rotation: Double? = nil, to widget: UnsafeMutablePointer<GtkWidget>) {
    GTKEffects.of(widget).isBackgroundEnclosed = true
    func combine(_ key: String, _ value: Double?, none: Double, _ both: (Double, Double) -> Double) -> Double {
        let inner = getWidgetDouble(widget, key: key)
        guard let value else { return inner ?? none }
        let result = inner.map { both($0, value) } ?? value
        setWidgetDouble(widget, key: key, value: result)
        return result
    }
    let css = gtkTransformCSS(offsetX: combine(gtkSwiftOffsetXKey, offsetX, none: 0, +),
                              offsetY: combine(gtkSwiftOffsetYKey, offsetY, none: 0, +),
                              scaleX: combine(gtkSwiftScaleXKey, scaleX, none: 1, *),
                              scaleY: combine(gtkSwiftScaleYKey, scaleY, none: 1, *),
                              rotation: combine(gtkSwiftRotationKey, rotation, none: 0, +))
    applyCSSToWidget(widget, properties: css)
}

/// `buildTransformCSS`, with no transform said too, to replace one that the
/// widget has.
func gtkTransformCSS(offsetX: Double, offsetY: Double, scaleX: Double, scaleY: Double, rotation: Double) -> String {
    let css = buildTransformCSS(offsetX: offsetX, offsetY: offsetY, scaleX: scaleX, scaleY: scaleY, rotation: rotation)
    return css.isEmpty ? "transform: none;" : css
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

/// The transform a rebuild animates of one widget; an opacity isn't animated.
/// Nil without a transform modifier: a view without one isn't the same view as
/// one with it, so it doesn't move to or from there.
func gtkAnimatableTransform(of widget: UnsafeMutablePointer<GtkWidget>) -> String? {
    let keys = [gtkSwiftOffsetXKey, gtkSwiftOffsetYKey, gtkSwiftScaleXKey, gtkSwiftScaleYKey, gtkSwiftRotationKey]
    let values = keys.map { getWidgetDouble(widget, key: $0) }
    if values.allSatisfy({ $0 == nil }) { return nil }
    return gtkTransformCSS(offsetX: values[0] ?? 0, offsetY: values[1] ?? 0, scaleX: values[2] ?? 1,
                           scaleY: values[3] ?? 1, rotation: values[4] ?? 0)
}

/// The widgets with the effects of the view that `widget` shows, innermost
/// first: the view in a box for a second background has effects of its own.
func gtkAnimatableWidgets(of widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
    var widgets = [widget]
    while GTKEffects.of(widgets[0]).isBox, let child = gtk_widget_get_first_child(widgets[0]) { widgets.insert(child, at: 0) }
    return widgets
}
